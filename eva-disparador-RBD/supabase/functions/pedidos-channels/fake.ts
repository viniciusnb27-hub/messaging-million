// Fake local da PORTA de canal, para teste. Reproduz o comportamento que importa ao motor:
// entrega ao menos uma vez, evento volta até receber ack, pedido pode demorar a existir,
// comando pode falhar. NÃO reproduz o formato de fio do iFood: esse formato não foi
// confirmado na documentação oficial (ver docs/mobipedidos/ifood-homologacao.md).
import {
  type CancellationReason,
  type CanonicalOrder,
  type ChannelAdapter,
  ChannelError,
  type ChannelEvent,
  type OutboundCommand,
  type StoreState,
} from "./ports.ts";

export class FakeChannel implements ChannelAdapter {
  readonly channelCode: string;
  readonly sent: OutboundCommand[] = [];
  readonly acked: string[] = [];
  pollCalls: string[][] = [];
  private queue: ChannelEvent[] = [];
  private orders = new Map<string, CanonicalOrder>();
  private notFoundLeft = new Map<string, number>();
  private commandFailures: ChannelError[] = [];
  reasons: CancellationReason[] = [{ code: "fake-1", description: "Motivo do fake" }];
  storeState: StoreState = "open";
  webhookSecret = "fake-secret";

  constructor(channelCode = "ifood") {
    this.channelCode = channelCode;
  }

  addOrder(order: CanonicalOrder, notFoundTimes = 0): void {
    this.orders.set(order.external_order_id, order);
    this.notFoundLeft.set(order.external_order_id, notFoundTimes);
  }

  push(event: ChannelEvent): void {
    this.queue.push(event);
  }

  failNextCommand(error: ChannelError): void {
    this.commandFailures.push(error);
  }

  pollEvents(merchantIds: string[]): Promise<ChannelEvent[]> {
    this.pollCalls.push(merchantIds);
    return Promise.resolve(this.queue.filter((e) => merchantIds.includes(e.externalMerchantId)));
  }

  ackEvents(eventIds: string[]): Promise<void> {
    this.acked.push(...eventIds);
    this.queue = this.queue.filter((e) => !eventIds.includes(e.externalEventId));
    return Promise.resolve();
  }

  fetchOrder(externalOrderId: string): Promise<CanonicalOrder> {
    const left = this.notFoundLeft.get(externalOrderId) ?? 0;
    const order = this.orders.get(externalOrderId);
    if (!order || left > 0) {
      this.notFoundLeft.set(externalOrderId, Math.max(0, left - 1));
      return Promise.reject(new ChannelError("MP-CHANNEL-404-EXTERNAL_ORDER", true, true));
    }
    return Promise.resolve(order);
  }

  listCancellationReasons(_externalOrderId: string): Promise<CancellationReason[]> {
    return Promise.resolve(this.reasons);
  }

  sendCommand(command: OutboundCommand): Promise<void> {
    const failure = this.commandFailures.shift();
    if (failure) return Promise.reject(failure);
    this.sent.push(command);
    return Promise.resolve();
  }

  fetchStoreState(_merchantId: string): Promise<StoreState> {
    return Promise.resolve(this.storeState);
  }

  parseWebhook(rawBody: string, headers: Headers): Promise<ChannelEvent[] | null> {
    if (headers.get("x-fake-signature") !== this.webhookSecret) return Promise.resolve(null);
    return Promise.resolve(JSON.parse(rawBody) as ChannelEvent[]);
  }
}
