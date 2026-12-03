"""Replay the original Rail writer in a fresh loopback PostgreSQL 16 cluster."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import socket
import subprocess
from tempfile import TemporaryDirectory


def prepare(migrations: Path, adapter: Path, expected_manifest: Path, destination: Path):
    source_families = (
        r"_n8n_workspace_event_display|_zapier_workspace_event_display|"
        r"_workspace_event_display(?:_[a-z0-9_]+)?|_record_workspace_rail_event|record_capability_run"
    )
    patterns = [
        re.compile(r"^[ \t]*CREATE\s+TABLE\s+IF\s+NOT\s+EXISTS\s+public\.(?:tenants|tenant_members|paige_workspace_events)\s*\(.*?^\);", re.I | re.M | re.S),
        re.compile(r"^[ \t]*ALTER\s+TABLE\s+public\.paige_workspace_events\b.*?;", re.I | re.M | re.S),
        re.compile(r"^[ \t]*(?:CREATE\s+INDEX\s+IF\s+NOT\s+EXISTS\s+(?:paige_workspace_events_tenant_time|idx_pwe_job_attempt|idx_pwe_llm_trace)\b|(?:REVOKE\s+ALL|GRANT\s+ALL)\s+ON\s+public\.paige_workspace_events\b).*?;", re.I | re.M | re.S),
        re.compile(r"^[ \t]*CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.(?:" + source_families + r")\s*\(.*?\bAS\s*(?P<tag>\$[a-zA-Z0-9_]*\$).*?(?P=tag)\s*;", re.I | re.M | re.S),
        re.compile(r"^[ \t]*(?:REVOKE\s+(?:ALL|EXECUTE)\s+ON|GRANT\s+EXECUTE\s+ON|DROP)\s+FUNCTION\s+(?:IF\s+EXISTS\s+)?public\.(?:" + source_families + r")\s*\(.*?;", re.I | re.M | re.S),
    ]
    blocks = re.compile(r"^[ \t]*DO\s+(?P<tag>\$[a-zA-Z0-9_]*\$)(?P<body>.*?)(?P=tag)\s*;", re.I | re.M | re.S)
    members = "20260629175341_e091cedf-65ba-49cd-a1e7-e5bbe5ec42bb.sql"
    base = "20261201000200_n8n_workspace_rail_events.sql"
    exceptions = ("20270411090000_", "20270416000000_")
    required = {
        members, base, "20270107000000_receipt_correlation_and_detail.sql",
        "20270411090000_one_record_capability_run_not_two.sql",
        "20270416000000_the_receipt_seam_lost_its_lock_to_an_overload.sql",
        "20271122000002_e2_commercial_read_receipt_labels.sql",
    }
    provenance=[]
    output=["CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role NOLOGIN BYPASSRLS;",
        "CREATE SCHEMA auth; CREATE TABLE auth.users(id uuid PRIMARY KEY);",
        "CREATE TABLE public.mcp_connections(connection_id uuid PRIMARY KEY);"]
    # These two input relations are test prerequisites for original foreign keys.
    # The event table, formatters, writer, constraints, and ACLs are original SQL.
    for path in sorted(migrations.glob("*.sql")):
        raw=path.read_bytes()
        sql=raw.decode("utf-8-sig").replace("\r\n","\n")
        if path.resolve() == adapter.resolve():
            continue
        if path.name == members:
            # The original tenant enums, tables, locally authored grants and RLS,
            # stopping before unrelated CRM setup or data backfill.
            cutoff=sql.index("-- ----- tenant_invite_tokens -----")
            span=sql[:cutoff]
            provenance.append((path.name,hashlib.sha256(sql.encode("utf-8")).hexdigest(),1))
            output.append(span)
            continue
        if not re.search(r"paige_workspace_events|_workspace_event_display|record_capability_run",sql,re.I):
            continue
        statements=[]
        for pattern in patterns:
            statements.extend((m.start(),m.group()) for m in pattern.finditer(sql))
        for m in blocks.finditer(sql):
            body=m.group("body").lower()
            if ("alter function public._workspace_event_display" in body
                or "select p.*,l.lanname" in body and "public._workspace_event_display" in body
                or path.name.startswith(exceptions) and "record_capability_run" in body):
                statements.append((m.start(),m.group()))
        if statements:
            provenance.append((path.name,hashlib.sha256(sql.encode("utf-8")).hexdigest(),len(statements)))
            output.extend(line for _,line in sorted(statements))
    missing=required - {x[0] for x in provenance}
    if missing or len(provenance)<20:
        raise RuntimeError(f"Missing canonical Rail source ancestry: {sorted(missing)}")
    manifest = "".join(f"{digest} {count:3} {file}\n" for file, digest, count in provenance)
    if manifest != expected_manifest.read_text(encoding="utf-8"):
        raise RuntimeError("Rail source manifest changed. Compare the canonical writer, grants and ledger before refreshing it.")
    output.append(adapter.read_text(encoding="utf-8-sig"))
    destination.write_text("\n\n".join(output) + "\n", encoding="utf-8", newline="\n")
    return len(provenance), sum(x[2] for x in provenance)


def run_proof(args):
    bins = args.postgres_bin.resolve()
    suffix = ".exe" if os.name == "nt" else ""
    env = {name: value for name, value in os.environ.items() if not name.startswith("PG")}
    env["PGOPTIONS"] = "-c statement_timeout=30000"

    def run(program, *argv):
        command = [str(bins / (program + suffix)), *map(str, argv)]
        options = {"check": True, "encoding": "utf-8", "env": env, "timeout": 90}
        # On Windows, a detached server can keep the pg_ctl capture pipes open.
        # pg_ctl start writes server diagnostics to its explicit private log.
        if os.name == "nt" and program == "pg_ctl":
            subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, **options)
            return ""
        return subprocess.run(command, capture_output=True, **options).stdout.strip()

    with TemporaryDirectory(prefix="paige-rail-native-") as directory:
        work = Path(directory)
        data = work / "database"
        setup = work / "original-rail.sql"
        files, statements = prepare(args.migrations, args.adapter, args.manifest, setup)
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        run("initdb", "-D", data, "-U", "postgres", "--auth=trust", "--no-locale", "--encoding=UTF8")
        connection = ["-h", "127.0.0.1", "-p", port, "-U", "postgres", "-w"]
        sql = [*connection, "-X", "-qAt", "-v", "ON_ERROR_STOP=1"]

        def query(database, statement):
            return run("psql", *sql, "-d", database, "-c", statement)

        log = work / "postgres.log"
        start_options = f"-h 127.0.0.1 -p {port} -c ssl=off"
        if os.name != "nt":
            start_options += " -c unix_socket_directories="
        try:
            try:
                run("pg_ctl", "-D", data, "-l", log, "-o", start_options, "-w", "-t", 25, "start")
            except subprocess.CalledProcessError as error:
                if log.is_file():
                    tail = log.read_text(encoding="utf-8", errors="replace").splitlines()[-8:]
                    raise RuntimeError("Disposable PostgreSQL failed to start:\n" + "\n".join(tail)) from error
                raise
            actual_data = Path(query("postgres", "SHOW data_directory"))
            server = query("postgres", "SHOW server_version_num")
            if not actual_data.samefile(data) or not re.fullmatch(r"16\d{4}", server):
                raise RuntimeError("Rail proof requires its own new PostgreSQL 16 cluster")
            query("postgres", "CREATE DATABASE original_rail")
            run("psql", *sql, "-d", "original_rail", "-f", setup)
            run("psql", *sql, "-d", "original_rail", "-f", args.proof_sql)
            receipt_sql = """
                SET ROLE paige_rail_runtime;
                SELECT public.read_cloud_source_admission_rail_v1(
                  '10000000-0000-4000-8000-000000000001',
                  '10000000-0000-4000-8000-000000000003',
                  '10000000-0000-4000-8000-000000000025');
            """
            before = json.loads(query("original_rail", receipt_sql))
            if before.get("state") != "recorded" or not before.get("receipt", {}).get("id"):
                raise RuntimeError("The scoped reader did not return an original Rail receipt")
            dump = work / "rail.dump"
            run("pg_dump", *connection, "-Fc", "-f", dump, "--dbname=original_rail")
            query("postgres", "CREATE DATABASE restored_rail")
            run("pg_restore", *connection, "--exit-on-error", "-d", "restored_rail", dump)
            if before != json.loads(query("restored_rail", receipt_sql)):
                raise RuntimeError("The original receipt changed across backup and restore")
            print(f"PASS: PostgreSQL {server}, {statements} source statements from {files} migrations")
            print("PASS: original writer and receipt ID, scope and revocation denial, replay and conflict, backup and restore")
        finally:
            if (data / "postmaster.pid").is_file():
                run("pg_ctl", "-D", data, "-m", "fast", "-w", "-t", 25, "stop")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--postgres-bin", type=Path, required=True)
    parser.add_argument("--migrations", type=Path, default=Path("supabase/migrations"))
    parser.add_argument("--adapter", type=Path,
                        default=Path("supabase/migrations/20271203000000_cloud_source_admission_rail.sql"))
    parser.add_argument("--manifest", type=Path, default=Path("scripts/proof/rail-cloud-source-first.sources"))
    parser.add_argument("--proof-sql", type=Path, default=Path("supabase/tests/cloud_source_admission_rail_native.sql"))
    try:
        run_proof(parser.parse_args())
    except subprocess.CalledProcessError as error:
        raise SystemExit((error.stderr or "").strip() or f"PostgreSQL proof command exited {error.returncode}") from error
