import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vitest";

const f = vi.hoisted(() => ({
  list: vi.fn(),
  analyze: vi.fn(),
  actor: { id: "fixture-operator" },
}));

vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    auth: {
      getUser: async () => ({ data: { user: f.actor } }),
      getSession: async () => ({ data: { session: { user: f.actor, access_token: "synthetic" } } }),
      onAuthStateChange: () => ({ data: { subscription: { unsubscribe: vi.fn() } } }),
    },
    from: (table: string) => {
      let subject = "";
      const query = {
        select: () => query,
        eq: (key: string, value: string) => {
          if (key === "user_id") subject = value;
          return query;
        },
        order: () => f.list(table, subject),
      };
      return query;
    },
    functions: { invoke: f.analyze },
  },
}));

vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn(), warning: vi.fn() } }));

import { ReportUploadTab } from "./ReportUploadTab";

globalThis.IS_REACT_ACT_ENVIRONMENT = true;

function deferred<T>() {
  let resolve: (value: T) => void = () => {};
  const promise = new Promise<T>((done) => { resolve = done; });
  return { promise, resolve };
}

function report(id: string, filename: string, status = "pending") {
  return {
    id, file_name: filename, analysis_status: status, report_type: "consumer",
    bureau_detected: null, estimated_score_impact: null,
    last_analyzed_at: null, created_at: "2026-01-01T00:00:00Z",
  };
}

it("keeps the new subject's read alive when a former subject action finishes", async () => {
  const host = document.createElement("div");
  document.body.append(host);
  const root = createRoot(host);
  const oldAction = deferred<{ data: { error: string }; error: null }>();
  const newHistory = deferred<{ data: ReturnType<typeof report>[]; error: null }>();
  f.list.mockReset()
    .mockResolvedValueOnce({ data: [report("upload-a", "A report.pdf", "failed")], error: null })
    .mockReturnValueOnce(newHistory.promise)
    .mockResolvedValueOnce({ data: [report("upload-a2", "A reopened.pdf")], error: null });
  f.analyze.mockReset().mockReturnValue(oldAction.promise);

  try {
    await act(async () => { root.render(<ReportUploadTab clientUserId="subject-a" />); });
    expect(host.textContent).toContain("A report.pdf");
    const retry = [...host.querySelectorAll("button")].find((button) => button.textContent === "Retry");
    expect(retry).toBeDefined();
    await act(async () => { retry?.click(); });
    expect(f.analyze).toHaveBeenCalledOnce();

    await act(async () => { root.render(<ReportUploadTab clientUserId="subject-b" />); });
    expect(host.textContent).not.toContain("A report.pdf");
    await act(async () => { oldAction.resolve({ data: { error: "synthetic failure" }, error: null }); });
    expect(f.list.mock.calls).toEqual([
      ["credit_report_uploads", "subject-a"],
      ["credit_report_uploads", "subject-b"],
    ]);

    await act(async () => { newHistory.resolve({ data: [report("upload-b", "B report.pdf")], error: null }); });
    expect(host.textContent).toContain("B report.pdf");

    await act(async () => { root.render(<ReportUploadTab clientUserId="subject-a" />); });
    expect(f.list).toHaveBeenLastCalledWith("credit_report_uploads", "subject-a");
    expect(host.textContent).toContain("A reopened.pdf");
    expect(host.textContent).not.toContain("B report.pdf");
  } finally {
    await act(async () => { root.unmount(); });
    host.remove();
  }
});
