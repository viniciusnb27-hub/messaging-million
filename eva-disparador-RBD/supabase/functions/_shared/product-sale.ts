import {
  ProductCheckoutError,
  type ProductCheckoutDependencies,
  type ProductCheckoutResult,
  runProductCheckout,
} from "./product-subscription-checkout.ts";

/**
 * MobiPedidos sale link (20261110180200). The buyer has no EVA user yet, so the
 * sale itself is the actor of the subscription. Acceptance and dispatch reuse
 * the store checkout: nothing activates before PAYMENT_RECEIVED, and the store
 * is created afterwards by the worker below.
 */
export type ProductSaleCustomer = {
  legal_name: string;
  document: string;
  phone: string;
  email: string;
};

export type ProductSaleAcceptInput = {
  token_hash: string | null;
  status_token_hash: string;
  plan_code: "COMPLETO" | "IA";
  idempotency_key: string;
  store_name: string;
  accepted_terms_version: string;
  ip_hash: string;
  user_agent_hash: string;
  customer: ProductSaleCustomer;
};

type Row = Record<string, unknown>;

export type ProductSaleDependencies = Omit<
  ProductCheckoutDependencies,
  "prepare" | "command" | "route"
> & {
  /** Service RPC eva_product_sale_accept: records the acceptance and the draft subscription. */
  accept(input: ProductSaleAcceptInput): Promise<Row>;
  /** Service RPC eva_product_subscription_command for the given actor. */
  command(actorKey: string, action: string, payload: Row): Promise<Row>;
  /** Service RPC eva_product_subscription_route for the given actor. */
  route(
    actorKey: string,
    subscriptionKey: string,
    route: Parameters<ProductCheckoutDependencies["route"]>[1],
  ): ReturnType<ProductCheckoutDependencies["route"]>;
};

/** The buyer sees only what the status page needs: no subscription key, no provider id. */
function publicBody(result: ProductCheckoutResult, statusToken: string): Row {
  const body = result.body;
  return {
    status: body.status,
    statusToken,
    paymentUrl: body.paymentUrl ?? null,
    pix: body.pix ?? null,
  };
}

export async function runProductSaleAccept(
  deps: ProductSaleDependencies,
  input: ProductSaleAcceptInput,
  statusToken: string,
): Promise<ProductCheckoutResult> {
  let actorKey: string | null = null;
  const actor = (): string => {
    if (!actorKey) throw new ProductCheckoutError(503, "product_checkout_context_unavailable");
    return actorKey;
  };
  let saleKey: string | null = null;
  const checkoutDeps: ProductCheckoutDependencies = {
    ...deps,
    prepare: async () => {
      const prepared = await deps.accept(input);
      if (typeof prepared.actorKey !== "string" || typeof prepared.saleKey !== "string")
        throw new ProductCheckoutError(503, "product_checkout_context_unavailable");
      actorKey = prepared.actorKey;
      saleKey = prepared.saleKey;
      return prepared;
    },
    command: (action, payload) => deps.command(actor(), action, payload),
    route: (subscriptionKey, route) => deps.route(actor(), subscriptionKey, route),
  };
  const result = await runProductCheckout(checkoutDeps, {
    product_code: "MOBIPEDIDOS",
    // Binds the provider customer to this sale, as a store id does in the store checkout.
    restaurant_id: input.idempotency_key,
    plan_code: input.plan_code,
    idempotency_key: input.idempotency_key,
    customer: {
      legal_name: input.customer.legal_name,
      document: input.customer.document,
      phone: input.customer.phone,
    },
  });
  deps.log("product_sale_accepted", { sale: saleKey, status: result.body.status });
  return { httpStatus: result.httpStatus, body: publicBody(result, statusToken) };
}

export type ProductSaleProvisionItem = {
  saleKey: string;
  email: string;
  name: string;
  adminUserId: string | null;
};

export type ProductSaleProvisionDependencies = {
  due(limit: number): Promise<ProductSaleProvisionItem[]>;
  /** Creates the buyer's auth user marked with the sale. Null when the e-mail is already taken. */
  createUser(item: ProductSaleProvisionItem): Promise<string | null>;
  /** Null asks the database for the user a previous attempt of this sale created. */
  bindUser(saleKey: string, userId: string | null): Promise<string | null>;
  apply(saleKey: string): Promise<void>;
  fail(saleKey: string, code: string): Promise<void>;
};

type CreateUserResult = {
  data: { user: { id: string } | null } | null;
  error: { code?: string } | null;
};

/**
 * Reads the Auth createUser answer. Only a taken e-mail is null: an outage or a
 * rate limit must not fail the sale as if the e-mail belonged to someone else.
 */
export function productSaleCreatedUser({ data, error }: CreateUserResult): string | null {
  if (error?.code === "email_exists") return null;
  if (error || !data?.user) throw new Error("product_sale_provision_unavailable");
  return data.user.id;
}

export type ProductSaleProvisionReceipt = {
  attempted: number;
  provisioned: number;
  failed: number;
};

/**
 * Creates the stores of the paid sales. An e-mail that already has an account
 * never becomes the owner: only a user this sale created is bound, and the
 * database checks that mark. One sale failing never stops the rest.
 */
export async function processProductSaleProvisioning(
  deps: ProductSaleProvisionDependencies,
  limit = 10,
): Promise<ProductSaleProvisionReceipt> {
  const items = await deps.due(limit);
  const receipt: ProductSaleProvisionReceipt = { attempted: 0, provisioned: 0, failed: 0 };
  for (const item of items) {
    receipt.attempted += 1;
    try {
      let adminUserId = item.adminUserId;
      if (!adminUserId) {
        const created = await deps.createUser(item);
        adminUserId = await deps.bindUser(item.saleKey, created);
      }
      if (!adminUserId) {
        await deps.fail(item.saleKey, "email_in_use");
        receipt.failed += 1;
        continue;
      }
      await deps.apply(item.saleKey);
      receipt.provisioned += 1;
    } catch {
      receipt.failed += 1;
      try {
        await deps.fail(item.saleKey, "provision_unavailable");
      } catch {
        // The sale stays PAID and comes back on the next round.
      }
    }
  }
  return receipt;
}

/** Same stable codes the page explains; anything else is generic. */
export const PRODUCT_SALE_CODE =
  /^(?:product_sale_[a-z_]{3,60}|product_checkout_[a-z_]{3,60}|product_subscription_[a-z_]{3,60})$/;
