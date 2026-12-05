export interface IdempotencyStore<T> {
  get(key: string): Promise<T | undefined>;
  putIfAbsent(key: string, value: T, expiresAt?: Date): Promise<boolean>;
}

export class MemoryIdempotencyStore<T> implements IdempotencyStore<T> {
  private readonly values = new Map<string, { value: T; expiresAt?: Date }>();

  async get(key: string): Promise<T | undefined> {
    const entry = this.values.get(key);
    if (!entry) return undefined;
    if (entry.expiresAt && entry.expiresAt.getTime() <= Date.now()) {
      this.values.delete(key);
      return undefined;
    }
    return entry.value;
  }

  async putIfAbsent(key: string, value: T, expiresAt?: Date): Promise<boolean> {
    if ((await this.get(key)) !== undefined) return false;
    const entry: { value: T; expiresAt?: Date } = { value };
    if (expiresAt) entry.expiresAt = expiresAt;
    this.values.set(key, entry);
    return true;
  }
}
