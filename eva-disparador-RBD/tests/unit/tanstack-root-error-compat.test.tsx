import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { ErrorComponent } from "@/routes/__root";

const mocks = vi.hoisted(() => ({
  invalidate: vi.fn(),
  reset: vi.fn(),
  useRouter: vi.fn(),
}));

vi.mock("@tanstack/react-router", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@tanstack/react-router")>();
  return {
    ...actual,
    createRootRouteWithContext: () => (options: unknown) => options,
    useRouter: mocks.useRouter,
  };
});

vi.mock("@/App", () => ({ default: () => <div>App</div> }));
vi.mock("@/components/eva", () => ({
  ErrorState: ({
    actions,
    code,
    description,
    title,
  }: {
    actions: Array<{ href?: string; label: string; onClick?: () => void }>;
    code: string;
    description: string;
    title: string;
  }) => (
    <section role="alert">
      <span>{code}</span>
      <h1>{title}</h1>
      <p>{description}</p>
      {actions.map((action) => (
        <button key={action.label} onClick={action.onClick}>
          {action.label}
        </button>
      ))}
    </section>
  ),
}));
vi.mock("@/styles.css?url", () => ({ default: "/styles.css" }));

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  mocks.invalidate.mockReset();
  mocks.reset.mockReset();
  mocks.useRouter.mockReset();
});

describe("TanStack root error boundary compatibility", () => {
  it.each([
    ["Error instances", new Error("private database detail")],
    ["non-Error thrown values", { detail: "private token detail" }],
  ])("renders a safe fallback and retries for %s", (_label, thrownValue) => {
    const consoleError = vi.spyOn(console, "error").mockImplementation(() => undefined);
    mocks.useRouter.mockReturnValue({ invalidate: mocks.invalidate });

    render(<ErrorComponent error={thrownValue} reset={mocks.reset} />);

    expect(screen.getByRole("alert")).toHaveTextContent("Esta página não carregou");
    expect(screen.getByRole("alert")).toHaveTextContent(
      "Algo falhou no carregamento da interface. Você pode tentar novamente ou voltar ao início.",
    );
    expect(
      screen.queryByText(/private database detail|private token detail/),
    ).not.toBeInTheDocument();
    expect(consoleError).toHaveBeenCalledWith(thrownValue);

    fireEvent.click(screen.getByRole("button", { name: "Tentar novamente" }));

    expect(mocks.invalidate).toHaveBeenCalledOnce();
    expect(mocks.reset).toHaveBeenCalledOnce();
  });
});
