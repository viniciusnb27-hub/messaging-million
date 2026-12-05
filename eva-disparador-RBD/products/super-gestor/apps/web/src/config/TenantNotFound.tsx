export function TenantNotFound({ message }: { message?: string }) {
  return (
    <main
      role="alert"
      style={{
        minHeight: "100vh",
        display: "grid",
        placeItems: "center",
        padding: "2rem",
        textAlign: "center",
        fontFamily: "system-ui, sans-serif",
      }}
    >
      <div>
        <h1 style={{ fontSize: "1.5rem", marginBottom: "0.5rem" }}>Cliente não encontrado</h1>
        <p>
          {message
            ? "Não foi possível carregar este endereço agora. Tente novamente em instantes."
            : "Este endereço não está associado a nenhum cliente ativo."}
        </p>
      </div>
    </main>
  );
}
