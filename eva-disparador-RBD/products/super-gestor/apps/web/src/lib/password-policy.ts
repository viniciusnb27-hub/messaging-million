/** Regras mínimas para a senha criada pelo convite ou pela recuperação. */
export const MIN_PASSWORD_LENGTH = 8;

export function passwordProblem(password: string, confirmation: string): string | null {
  if (password.length < MIN_PASSWORD_LENGTH) {
    return `A senha precisa ter pelo menos ${MIN_PASSWORD_LENGTH} caracteres.`;
  }
  if (!/[A-Za-z]/.test(password) || !/\d/.test(password)) {
    return "Use letras e números na senha.";
  }
  if (password !== confirmation) {
    return "As duas senhas não são iguais.";
  }
  return null;
}

/** Endereço para onde o e-mail de convite ou de recuperação deve voltar. */
export function setPasswordRedirectUrl(origin: string): string {
  return `${origin.replace(/\/+$/, "")}/definir-senha`;
}
