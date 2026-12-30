// Tipos do cliente memjs 1.3, na forma com Promise (sem callback). O pacote não
// traz declarações de tipo e @types/memjs não está nas dependências do
// repositório; sem este arquivo, `import memjs from "memjs"` não passa no
// `npm run typecheck`. A declaração vale para todos os .ts do repositório
// (o tsconfig.json inclui a pasta types/).
declare module "memjs" {
  interface Options {
    /** Expiração padrão, em segundos, das chaves gravadas por este cliente. */
    expires?: number;
    retries?: number;
    timeout?: number;
    failover?: boolean;
  }

  class Client {
    static create(servers?: string, options?: Options): Client;
    /** No miss, `value` e `flags` vêm null. */
    get(key: string): Promise<{ value: Buffer | null; flags: Buffer | null }>;
    set(key: string, value: string | Buffer, options?: { expires?: number }): Promise<boolean>;
    add(key: string, value: string | Buffer, options?: { expires?: number }): Promise<boolean>;
    replace(key: string, value: string | Buffer, options?: { expires?: number }): Promise<boolean>;
    delete(key: string): Promise<boolean>;
    increment(key: string, amount: number, options?: { initial?: number; expires?: number }): Promise<{ success: boolean; value: number | null }>;
    decrement(key: string, amount: number, options?: { initial?: number; expires?: number }): Promise<{ success: boolean; value: number | null }>;
    append(key: string, value: string | Buffer): Promise<boolean>;
    prepend(key: string, value: string | Buffer): Promise<boolean>;
    touch(key: string, expires: number): Promise<boolean>;
    flush(): Promise<Record<string, boolean>>;
    stats(callback: (err: Error | null, server: string, stats: Record<string, string> | null) => void): void;
    quit(): void;
    close(): void;
  }

  const memjs: { Client: typeof Client };
  export default memjs;
}
