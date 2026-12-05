/** Itens "de a até b de total" para a página atual (página começa em 1). */
export function pageRange(page: number, pageSize: number, total: number) {
  if (total <= 0) return { from: 0, to: 0, pages: 1 };
  const pages = Math.max(1, Math.ceil(total / pageSize));
  const safePage = Math.min(Math.max(1, page), pages);
  return { from: (safePage - 1) * pageSize + 1, to: Math.min(safePage * pageSize, total), pages };
}
