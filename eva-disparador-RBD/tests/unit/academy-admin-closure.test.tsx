import { cleanup, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";
import AcademyAdminV11Page from "@/pages/v11/AcademyAdminV11Page";
import AcademyNativeV11Page from "@/pages/v11/AcademyNativeV11Page";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";

const state = vi.hoisted(() => ({ canManage: true, userId: "admin" }));
const snapshot = {
  courses: [{ id: "course", title: "Curso comum", pass_score_bps: 7000 }],
  modules: [],
  lessons: [],
  enrollments: [
    {
      id: "enrollment-a",
      course_id: "course",
      user_id: "student-a",
      status: "PASSED",
      progress_bps: 10000,
    },
    {
      id: "enrollment-b",
      course_id: "course",
      user_id: "student-b",
      status: "ENROLLED",
      progress_bps: 2500,
    },
  ],
  progress: [],
  certifications: [
    {
      id: "cert-a",
      course_id: "course",
      user_id: "student-a",
      certification_key: "course:v1",
      status: "ACTIVE",
      score_bps: 9000,
      issued_at: "2026-09-06",
    },
  ],
  externalEffects: false as const,
};

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "company", userId: state.userId } }),
}));
vi.mock("@/lib/eva/v11/runtime", () => ({
  hasEvaV11Capability: () => state.canManage,
  hasEvaV11Flag: () => false,
}));
vi.mock("@/lib/eva/academy", () => ({
  useEvaAcademy: () => ({
    query: { data: snapshot, error: null, isLoading: false },
    enroll: { error: null },
    completeLesson: { error: null },
    certify: { error: null },
    proposeCourse: { isPending: false, mutate: vi.fn() },
    proposeModule: { isPending: false, mutate: vi.fn() },
    proposeLesson: { isPending: false, mutate: vi.fn() },
    reviewContent: { isPending: false, mutate: vi.fn() },
  }),
}));

afterEach(() => {
  cleanup();
  state.canManage = true;
  state.userId = "admin";
});

function renderPage(page: React.ReactNode) {
  return render(<QueryClientProvider client={new QueryClient()}>{page}</QueryClientProvider>);
}

describe("Academy closure administrative and learner boundaries", () => {
  it("declares the company progress route only for roles with the explicit company-read capability", () => {
    expect(EVA_V11_MODULES.find((module) => module.key === "academy.admin")).toMatchObject({
      path: "/gestao/academy",
      capability: "academy.content.publish",
      roles: ["c_level"],
    });
  });

  it("lists two learners sharing one course without collapsing by course_id", () => {
    renderPage(<AcademyAdminV11Page />);
    expect(screen.getByText("enrollment-a")).toBeInTheDocument();
    expect(screen.getByText("enrollment-b")).toBeInTheDocument();
    expect(screen.getByText("student-a")).toBeInTheDocument();
    expect(screen.getByText("student-b")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /emitir certificação/i })).not.toBeInTheDocument();
  });

  it("does not render administrative data without academy.content.publish", () => {
    state.canManage = false;
    renderPage(<AcademyAdminV11Page />);
    expect(screen.getByText("Gestão Academy indisponível")).toBeInTheDocument();
    expect(screen.queryByText("enrollment-a")).not.toBeInTheDocument();
    expect(screen.queryByText("student-a")).not.toBeInTheDocument();
  });

  it("shows only the runtime learner enrollment and certification", () => {
    state.userId = "student-b";
    renderPage(<AcademyNativeV11Page />);
    expect(screen.getByText("25%")).toBeInTheDocument();
    expect(screen.queryByText("CERTIFICADO")).not.toBeInTheDocument();
    expect(screen.queryByText("student-a")).not.toBeInTheDocument();
  });
});
