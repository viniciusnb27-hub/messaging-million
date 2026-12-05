import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider, useMutation } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";
import AcademyNativeV11Page from "@/pages/v11/AcademyNativeV11Page";

const state = vi.hoisted(() => ({
  enrolled: false,
  passed: false,
  grantsPrivilege: false,
  pending: null as Promise<void> | null,
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "company", userId: "student" } }),
}));
vi.mock("@/lib/eva/v11/runtime", () => ({
  hasEvaV11Capability: () => false,
  hasEvaV11Flag: () => false,
}));
vi.mock("@/lib/eva/academy", () => ({
  useEvaAcademy: () => {
    const reject = async () => {
      if (state.pending) await state.pending;
      throw new Error("provider_internal_error");
    };
    return {
      query: {
        isLoading: false,
        error: null,
        data: {
          courses: [
            {
              id: "course",
              title: "Curso",
              grants_capability: state.grantsPrivilege ? "org.manage" : null,
            },
          ],
          enrollments: state.enrolled
            ? [
                {
                  id: "enrollment",
                  course_id: "course",
                  user_id: "student",
                  status: state.passed ? "PASSED" : "ENROLLED",
                },
              ]
            : [],
          modules: [{ id: "module", course_id: "course", title: "Módulo" }],
          lessons: [
            {
              id: "lesson",
              module_id: "module",
              title: "Aula",
              lesson_type: "CONTENT",
              content_text: "Texto fictício apenas para teste de feedback.",
              required: true,
            },
          ],
          progress: [],
          certifications: [],
        },
      },
      enroll: useMutation({ mutationFn: reject }),
      completeLesson: useMutation({ mutationFn: reject }),
      certify: useMutation({ mutationFn: reject }),
    };
  },
}));

afterEach(() => {
  cleanup();
  state.enrolled = false;
  state.passed = false;
  state.grantsPrivilege = false;
  state.pending = null;
});

function renderAcademy() {
  const client = new QueryClient({ defaultOptions: { mutations: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <AcademyNativeV11Page />
    </QueryClientProvider>,
  );
}

describe("Academy mutation feedback", () => {
  it("disables enrollment and shows its pending label until the request settles", async () => {
    let finish!: () => void;
    state.pending = new Promise<void>((resolve) => {
      finish = resolve;
    });
    renderAcademy();
    fireEvent.click(screen.getByRole("button", { name: "Iniciar curso" }));
    expect(await screen.findByRole("button", { name: "Iniciando curso…" })).toBeDisabled();
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    finish();
    expect(await screen.findByRole("alert")).toHaveTextContent("Não foi possível iniciar o curso.");
    expect(screen.getByRole("button", { name: "Iniciar curso" })).toBeEnabled();
  });

  it.each([
    ["Iniciar curso", "Não foi possível iniciar o curso.", false, false],
    ["Concluir", "Não foi possível concluir a aula.", true, false],
    ["Emitir certificação", "Não foi possível emitir a certificação.", true, true],
  ] as const)(
    "reports rejection of %s without claiming success",
    async (button, message, enrolled, passed) => {
      state.enrolled = enrolled;
      state.passed = passed;
      renderAcademy();
      fireEvent.click(screen.getByRole("button", { name: button }));
      expect(await screen.findByRole("alert")).toHaveTextContent(message);
      expect(screen.queryByText("provider_internal_error")).not.toBeInTheDocument();
      expect(screen.queryByText("Concluída")).not.toBeInTheDocument();
      expect(screen.queryByText("Certificação emitida")).not.toBeInTheDocument();
      expect(screen.getByRole("button", { name: button })).toBeEnabled();
    },
  );

  it("keeps self-issued privilege certification unavailable", () => {
    state.enrolled = true;
    state.passed = true;
    state.grantsPrivilege = true;
    renderAcademy();
    expect(screen.queryByRole("button", { name: "Emitir certificação" })).not.toBeInTheDocument();
    expect(screen.getByText("Aguardando gestor")).toBeInTheDocument();
  });
});
