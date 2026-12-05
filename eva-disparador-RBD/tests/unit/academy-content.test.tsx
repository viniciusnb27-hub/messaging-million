import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";
import AcademyNativeV11Page from "@/pages/v11/AcademyNativeV11Page";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: mocks.rpc } }));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "company", userId: "student" } }),
}));
vi.mock("@/lib/eva/v11/runtime", () => ({
  hasEvaV11Capability: () => false,
  hasEvaV11Flag: () => false,
}));
afterEach(() => {
  cleanup();
  vi.resetAllMocks();
});

function show(content: unknown, lessonType = "CONTENT", certificationStatus?: string) {
  mocks.rpc.mockImplementation(async (name: string) => ({
    data:
      name === "eva_academy_snapshot"
        ? {
            courses: [{ id: "course", title: "Curso de teste", pass_score_bps: 7000 }],
            modules: [{ id: "module", course_id: "course", title: "Módulo de teste" }],
            lessons: [
              {
                id: "lesson",
                module_id: "module",
                title: "Aula de teste",
                lesson_type: lessonType,
                content_text: content,
                required: true,
              },
            ],
            enrollments: [
              {
                id: "enrollment",
                course_id: "course",
                user_id: "student",
                status: "ENROLLED",
                progress_bps: 0,
              },
            ],
            progress: [],
            certifications: certificationStatus
              ? [
                  {
                    id: "certification",
                    course_id: "course",
                    user_id: "student",
                    certification_key: "course:v1",
                    status: certificationStatus,
                    score_bps: 9000,
                    issued_at: "2026-09-05T00:00:00.000Z",
                  },
                ]
              : [],
            externalEffects: false,
          }
        : {},
    error: null,
  }));
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
  });
  return render(
    <QueryClientProvider client={client}>
      <AcademyNativeV11Page />
    </QueryClientProvider>,
  );
}

describe("Academy published text and learner completion", () => {
  it("renders escaped text without turning HTML or URLs into active content", async () => {
    const text = '<script>alert("fixture")</script> https://unapproved.invalid';
    const { container } = show(text);
    expect(await screen.findByText(text)).toBeInTheDocument();
    expect(container.querySelector("script, iframe, a[href]")).toBeNull();
    expect(screen.getByRole("button", { name: "Concluir" })).toBeEnabled();
  });

  it.each([null, undefined, "", "   ", { html: "unapproved" }])(
    "does not complete content missing approved text %#",
    async (content) => {
      show(content);
      expect(await screen.findByText("Conteúdo ainda não disponibilizado.")).toBeInTheDocument();
      const button = screen.getByRole("button", { name: "Concluir" });
      expect(button).toBeDisabled();
      fireEvent.click(button);
      expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_academy_complete_lesson")).toBe(
        false,
      );
    },
  );

  it("submits content completion without any learner-declared score", async () => {
    show("Texto fictício de teste, não currículo publicado.");
    fireEvent.click(await screen.findByRole("button", { name: "Concluir" }));
    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith("eva_academy_complete_lesson", {
        p_enrollment_id: "enrollment",
        p_lesson_id: "lesson",
        p_evidence: { source: "EVA_ACADEMY_UI" },
        p_score_bps: null,
        p_idempotency_key: expect.any(String),
      }),
    );
    const args = mocks.rpc.mock.calls.find(([name]) => name === "eva_academy_complete_lesson")?.[1];
    expect(args).toHaveProperty("p_score_bps", null);
    expect(args).toHaveProperty("p_idempotency_key");
  });

  it.each(["QUIZ", "SIMULATION", "CHECKPOINT"])(
    "keeps %s assessment with the responsible person",
    async (type) => {
      show("Instruções da avaliação fictícia.", type);
      expect(await screen.findByText(/Avaliação ainda não disponibilizada/)).toBeInTheDocument();
      expect(screen.queryByRole("textbox")).not.toBeInTheDocument();
      expect(screen.queryByRole("button", { name: "Concluir" })).not.toBeInTheDocument();
      expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_academy_complete_lesson")).toBe(
        false,
      );
    },
  );

  it("does not label a revoked certification as active or offer generic reissue", async () => {
    show("Texto publicado de teste.", "CONTENT", "REVOKED");

    expect(await screen.findByText("CERTIFICAÇÃO REVOGADA")).toBeInTheDocument();
    expect(screen.queryByText("CERTIFICADO")).not.toBeInTheDocument();
    expect(screen.queryByText("Certificação emitida")).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Emitir certificação" })).not.toBeInTheDocument();
    expect(screen.getByText(/Status: REVOKED/)).toBeInTheDocument();
  });
});
