import { ArrowLeft, LoaderCircle, Save, Search } from "lucide-react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useMemo, useRef, useState, type ChangeEvent, type FormEvent } from "react";
import { Link, Navigate, useNavigate, useSearchParams } from "react-router-dom";
import { toast } from "sonner";
import type { PlatformModule } from "@yatta/tenant-config";
import { Button, Card, Field } from "../components/ui";
import { PaymentConditionsSection } from "../components/financing/PaymentConditionsSection";
import {
  resolveChargeTerms,
  resolveSalePaymentPlan,
} from "../components/financing/payment-conditions";
import { suggestedChargeTerms } from "../components/financing/tenant-charge-terms";
import { useSuggestedPaymentConditions } from "../components/financing/use-suggested-conditions";
import { inventoryQueryKey, inventoryRepository } from "../components/vehicles/inventory-data";
import { useAssetCustomers, useAssets } from "../data/assets-platform-data";
import { useTenantRuntime } from "../config/TenantRuntime";
import {
  centsToCurrencyInput,
  chargeTermsPayload,
  currencyToCents,
  filterAgreementAssets,
  invokeAssetOperation,
  type AssetOperationAction,
} from "../lib/asset-operations";
import {
  lookupCompanyByCnpj,
  type CompanyLookupData,
  type CompanyLookupMetadata,
} from "../lib/company-lookup";

type OperationType =
  | "counterparty"
  | "vehicle"
  | "property"
  | "vehicle-sale"
  | "property-lease"
  | "vehicle-rental"
  | "expense";

const operationMetadata: Record<
  OperationType,
  {
    title: string;
    description: string;
    action: AssetOperationAction;
    returnTo: string;
  }
> = {
  counterparty: {
    title: "Novo cliente ou empresa",
    description: "Cadastro seguro para contratos, recebíveis e segunda via.",
    action: "upsert-counterparty",
    returnTo: "/clientes",
  },
  vehicle: {
    title: "Cadastrar veículo",
    description: "Veículo para venda, estoque ou locação.",
    action: "create-vehicle",
    returnTo: "/patrimonio",
  },
  property: {
    title: "Cadastrar imóvel",
    description: "Imóvel próprio destinado à locação.",
    action: "create-property",
    returnTo: "/patrimonio",
  },
  "vehicle-sale": {
    title: "Nova venda de veículo",
    description: "Venda à vista ou parcelada com cronograma de recebíveis.",
    action: "create-vehicle-sale",
    returnTo: "/vendas-veiculos",
  },
  "property-lease": {
    title: "Nova locação de imóvel",
    description: "Cadastre imóvel, devedor e regras de cobrança mensal em um único fluxo.",
    action: "create-property-lease-bundle",
    returnTo: "/locacoes-imoveis",
  },
  "vehicle-rental": {
    title: "Nova locação de veículo",
    description: "Contrato para motorista de aplicativo com cobrança recorrente.",
    action: "create-vehicle-rental",
    returnTo: "/locacoes-veiculos",
  },
  expense: {
    title: "Registrar despesa de ativo",
    description: "Manutenção, imposto, seguro, multa ou reparo.",
    action: "add-expense",
    returnTo: "/despesas-ativos",
  },
};

const operationModuleOptions: Record<OperationType, readonly PlatformModule[]> = {
  counterparty: ["customers"],
  vehicle: ["vehicle_sales", "vehicle_rentals"],
  property: ["assets"],
  "vehicle-sale": ["vehicle_sales"],
  "property-lease": ["property_leases"],
  "vehicle-rental": ["vehicle_rentals"],
  expense: ["asset_expenses"],
};

function text(data: FormData, key: string): string {
  const value = data.get(key);
  return typeof value === "string" ? value.trim() : "";
}

function money(data: FormData, key: string): string {
  return currencyToCents(text(data, key));
}

function nullableMoney(data: FormData, key: string): string {
  const value = text(data, key);
  return value ? currencyToCents(value) : "";
}

function formatCompanyActivity(value: unknown): string {
  if (typeof value === "string") return value;
  if (typeof value === "number" || typeof value === "boolean") return String(value);
  if (!value || typeof value !== "object") return "";
  const activity = value as Record<string, unknown>;
  const formatted = [activity.code, activity.description ?? activity.name]
    .filter((part): part is string | number => typeof part === "string" || typeof part === "number")
    .join(" — ");
  return formatted || JSON.stringify(value) || "";
}

function summarizeCompanyFields(value: unknown): string {
  if (typeof value === "string" || typeof value === "number") return String(value);
  if (!value || typeof value !== "object") return "";
  return Object.entries(value as Record<string, unknown>)
    .map(([key, item]) => {
      if (typeof item !== "string" && typeof item !== "number") return "";
      return `${key.replaceAll("_", " ")}: ${item}`;
    })
    .filter(Boolean)
    .join(" · ");
}

function companyLookupSource(metadata: CompanyLookupMetadata | null): string {
  if (metadata?.authority === "YATTA_COFRE_CNPJ" || metadata?.provider === "YATTA_COFRE_CNPJ") {
    return "Base interna Yatta";
  }
  return "Fonte cadastral autorizada";
}

function companyLookupRetrievedAt(metadata: CompanyLookupMetadata | null): string {
  const value = metadata?.retrieved_at;
  if (!value) return "";
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "";
  return date.toLocaleString("pt-BR");
}

function companyProfileForStorage(company: CompanyLookupData): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries(company).filter(([key]) => key.toLowerCase() !== "cnpj"),
  );
}

function CommonAgreementFields({
  vehiclesOnly = false,
  propertiesOnly = false,
  includeCounterparty = true,
  includeAsset = true,
  availableOnly = false,
  counterpartyLabel = "Cliente, comprador ou locatário",
  assetValue,
  onAssetChange,
  assetHint,
}: {
  vehiclesOnly?: boolean;
  propertiesOnly?: boolean;
  includeCounterparty?: boolean;
  includeAsset?: boolean;
  availableOnly?: boolean;
  counterpartyLabel?: string;
  /** Quando informado, o campo "Ativo" fica controlado (pré-seleção pela URL). */
  assetValue?: string;
  onAssetChange?: (assetId: string) => void;
  assetHint?: string;
}) {
  const assets = useAssets();
  const customers = useAssetCustomers();
  const filteredAssets = filterAgreementAssets(assets.data ?? [], {
    vehiclesOnly,
    propertiesOnly,
    availableOnly,
  });
  const emptyHint =
    assets.isSuccess && filteredAssets.length === 0
      ? availableOnly
        ? "Nenhum ativo disponível agora. Cadastre um novo ou libere um no estoque."
        : "Nenhum ativo cadastrado."
      : undefined;
  const controlled =
    assetValue === undefined
      ? {}
      : {
          value: filteredAssets.some((asset) => asset.id === assetValue) ? assetValue : "",
          onChange: (event: ChangeEvent<HTMLSelectElement>) => onAssetChange?.(event.target.value),
        };

  return (
    <>
      {includeAsset && (
        <Field label="Ativo" hint={assetHint ?? emptyHint}>
          <select name="assetId" required {...controlled}>
            <option value="">Selecione</option>
            {filteredAssets.map((asset) => (
              <option key={asset.id} value={asset.id}>
                {asset.code} — {asset.name}
              </option>
            ))}
          </select>
        </Field>
      )}
      {includeCounterparty && (
        <Field label={counterpartyLabel}>
          <select name="counterpartyId" required>
            <option value="">Selecione</option>
            {(customers.data ?? []).map((customer) => (
              <option key={customer.id} value={customer.id}>
                {customer.name} — {customer.document}
              </option>
            ))}
          </select>
        </Field>
      )}
    </>
  );
}

export function AssetOperationPage() {
  const { tenant, hasModule } = useTenantRuntime();
  const navigate = useNavigate();
  const [params] = useSearchParams();
  const requested = params.get("tipo") ?? "counterparty";
  const type: OperationType =
    requested in operationMetadata ? (requested as OperationType) : "counterparty";
  const allowed = operationModuleOptions[type].some((module) => hasModule(module));
  const meta = operationMetadata[type];
  const [submitting, setSubmitting] = useState(false);
  const [propertyMode, setPropertyMode] = useState<"NEW" | "EXISTING">("NEW");
  const [counterpartyMode, setCounterpartyMode] = useState<"NEW" | "EXISTING">("NEW");
  const [debtorType, setDebtorType] = useState<"PERSON" | "LEGAL_ENTITY">("PERSON");
  const [cnpj, setCnpj] = useState("");
  const [company, setCompany] = useState<CompanyLookupData | null>(null);
  const [companyMetadata, setCompanyMetadata] = useState<CompanyLookupMetadata | null>(null);
  const [companyName, setCompanyName] = useState("");
  const [companyTradeName, setCompanyTradeName] = useState("");
  const [personName, setPersonName] = useState("");
  const [lookupLoading, setLookupLoading] = useState(false);
  const [lookupError, setLookupError] = useState("");
  const [manualCompanyEntry, setManualCompanyEntry] = useState(false);
  const [salePriceText, setSalePriceText] = useState("");
  // Juros, multa e mora: sugestões do tenant (business-rules), sempre editáveis.
  const [saleConditions, setSaleConditions] = useSuggestedPaymentConditions(
    "sale",
    "vehicleSale",
    tenant,
  );
  const [rentalConditions, setRentalConditions] = useSuggestedPaymentConditions(
    "rental",
    type === "property-lease" ? "propertyLease" : "vehicleRental",
    tenant,
  );
  const hasTenantSuggestion = Boolean(
    suggestedChargeTerms(
      tenant,
      type === "vehicle-sale"
        ? "vehicleSale"
        : type === "property-lease"
          ? "propertyLease"
          : "vehicleRental",
    ),
  );
  const suggestionNote = hasTenantSuggestion
    ? "Valores sugeridos pelas regras comerciais cadastradas. Altere se a negociação for diferente."
    : undefined;

  // Pré-seleção vinda do estoque: /operacoes/nova?tipo=vehicle-sale&assetId=<id>.
  const requestedAssetId = params.get("assetId") ?? "";
  const [selectedAssetId, setSelectedAssetId] = useState(requestedAssetId);
  const [assetRequest, setAssetRequest] = useState(`${type}:${requestedAssetId}`);
  if (assetRequest !== `${type}:${requestedAssetId}`) {
    setAssetRequest(`${type}:${requestedAssetId}`);
    setSelectedAssetId(requestedAssetId);
  }
  const queryClient = useQueryClient();
  const allAssets = useAssets();
  const inventory = useQuery({
    queryKey: inventoryQueryKey(tenant.slug),
    queryFn: () => inventoryRepository.list(tenant.slug),
    enabled: type === "vehicle-sale" && allowed,
  });
  const listedPriceCents =
    type === "vehicle-sale"
      ? (inventory.data?.find((vehicle) => vehicle.id === selectedAssetId)?.listedPriceCents ??
        null)
      : null;
  const suggestedPriceText =
    listedPriceCents !== null && listedPriceCents > 0n
      ? centsToCurrencyInput(listedPriceCents)
      : "";
  const autoPrice = useRef("");
  useEffect(() => {
    if (!suggestedPriceText) return;
    setSalePriceText((current) => {
      if (current.trim() && current !== autoPrice.current) return current;
      autoPrice.current = suggestedPriceText;
      return suggestedPriceText;
    });
  }, [suggestedPriceText]);
  const requestedAssetUnavailable =
    Boolean(requestedAssetId) &&
    allAssets.isSuccess &&
    (type === "vehicle-sale" || type === "vehicle-rental") &&
    !filterAgreementAssets(allAssets.data ?? [], {
      vehiclesOnly: true,
      availableOnly: true,
    }).some((asset) => asset.id === requestedAssetId);
  const assetHint = requestedAssetUnavailable
    ? "O veículo escolhido no estoque não está disponível. Selecione outro."
    : undefined;
  const lookupRequestId = useRef(0);
  const lookupContext = useRef({
    tenantSlug: tenant.slug,
    propertyMode,
    counterpartyMode,
    debtorType,
    cnpj,
  });
  lookupContext.current = {
    tenantSlug: tenant.slug,
    propertyMode,
    counterpartyMode,
    debtorType,
    cnpj,
  };
  const today = useMemo(() => new Date().toISOString().slice(0, 10), []);

  function invalidateCompanyLookup(nextContext = lookupContext.current) {
    lookupRequestId.current += 1;
    lookupContext.current = nextContext;
    setLookupLoading(false);
  }

  async function handleCnpjLookup() {
    const requestId = ++lookupRequestId.current;
    const requestContext = {
      tenantSlug: tenant.slug,
      propertyMode,
      counterpartyMode,
      debtorType,
      cnpj,
    };
    lookupContext.current = requestContext;
    const requestIsCurrent = () => {
      const current = lookupContext.current;
      return (
        requestId === lookupRequestId.current &&
        current.tenantSlug === requestContext.tenantSlug &&
        current.propertyMode === requestContext.propertyMode &&
        current.counterpartyMode === requestContext.counterpartyMode &&
        current.debtorType === requestContext.debtorType &&
        current.cnpj === requestContext.cnpj
      );
    };

    setLookupLoading(true);
    setCompany(null);
    setCompanyMetadata(null);
    setLookupError("");
    setManualCompanyEntry(false);
    try {
      const result = await lookupCompanyByCnpj(
        requestContext.tenantSlug,
        requestContext.cnpj,
        requestContext.propertyMode,
      );
      if (!requestIsCurrent()) return;

      setCompany(result.data);
      setCompanyMetadata(result.metadata);
      const legalName = String(result.data.legal_name ?? "");
      const tradeName = String(result.data.trade_name ?? "");
      setCompanyName(legalName);
      setCompanyTradeName(tradeName);
      toast.success("Dados da empresa carregados. Confira antes de salvar.");
    } catch (error) {
      if (!requestIsCurrent()) return;

      const message = error instanceof Error ? error.message : "Não foi possível consultar o CNPJ.";
      setLookupError(message);
      toast.error(message);
    } finally {
      if (requestId === lookupRequestId.current) setLookupLoading(false);
    }
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setSubmitting(true);
    try {
      if (
        type === "property-lease" &&
        counterpartyMode === "NEW" &&
        debtorType === "LEGAL_ENTITY" &&
        !company &&
        !manualCompanyEntry
      ) {
        throw new Error("Consulte o CNPJ ou escolha o preenchimento manual antes de salvar.");
      }
      const data = new FormData(event.currentTarget);
      let payload: Record<string, unknown>;

      switch (type) {
        case "counterparty":
          payload = {
            externalReference: text(data, "externalReference"),
            displayName: text(data, "displayName"),
            legalName: text(data, "legalName"),
            tradeName: text(data, "tradeName"),
            identifier: text(data, "identifier"),
            billingPhone: text(data, "billingPhone"),
            billingEmail: text(data, "billingEmail"),
            status: "ACTIVE",
          };
          break;
        case "vehicle":
          payload = {
            code: text(data, "code"),
            name: text(data, "name"),
            plate: text(data, "plate"),
            renavam: text(data, "renavam"),
            chassis: text(data, "chassis"),
            make: text(data, "make"),
            model: text(data, "model"),
            trim: text(data, "trim"),
            manufactureYear: Number(text(data, "manufactureYear")),
            modelYear: Number(text(data, "modelYear")),
            color: text(data, "color"),
            fuel: text(data, "fuel"),
            usageType: text(data, "usageType"),
            mileage: Number(text(data, "mileage") || 0),
            acquisitionDate: text(data, "acquisitionDate"),
            acquisitionCostCents: nullableMoney(data, "acquisitionCost"),
            currentValueCents: nullableMoney(data, "currentValue"),
            status: "AVAILABLE",
          };
          break;
        case "property":
          payload = {
            code: text(data, "code"),
            name: text(data, "name"),
            propertyType: text(data, "propertyType"),
            street: text(data, "street"),
            number: text(data, "number"),
            complement: text(data, "complement"),
            neighborhood: text(data, "neighborhood"),
            city: text(data, "city"),
            state: text(data, "state"),
            postalCode: text(data, "postalCode"),
            registry: text(data, "registry"),
            areaSquareMeters: text(data, "areaSquareMeters"),
            bedrooms: text(data, "bedrooms"),
            bathrooms: text(data, "bathrooms"),
            parkingSpaces: text(data, "parkingSpaces"),
            furnished: data.get("furnished") === "on",
            acquisitionDate: text(data, "acquisitionDate"),
            acquisitionCostCents: nullableMoney(data, "acquisitionCost"),
            currentValueCents: nullableMoney(data, "currentValue"),
            status: "AVAILABLE",
          };
          break;
        case "vehicle-sale": {
          const plan = resolveSalePaymentPlan(saleConditions, salePriceText);
          payload = {
            assetId: text(data, "assetId"),
            counterpartyId: text(data, "counterpartyId"),
            saleMode: plan.saleMode,
            salePriceCents: plan.salePriceCents.toString(),
            downPaymentCents: plan.downPaymentCents.toString(),
            receivablePrincipalCents: plan.principalCents.toString(),
            installmentCount: plan.installmentCount,
            firstDueDate: plan.firstDueDate,
            frequency: plan.frequency,
            startsAt: today,
            ...chargeTermsPayload(plan.terms),
          };
          break;
        }
        case "property-lease":
          payload = {
            propertyMode,
            property:
              propertyMode === "EXISTING"
                ? { mode: "EXISTING", assetId: text(data, "assetId") }
                : {
                    mode: "NEW",
                    code:
                      text(data, "propertyCode") ||
                      `IMV-${crypto.randomUUID().slice(0, 8).toUpperCase()}`,
                    name: text(data, "propertyName"),
                    propertyType: text(data, "propertyType"),
                    street: text(data, "street"),
                    number: text(data, "number"),
                    complement: text(data, "complement"),
                    neighborhood: text(data, "neighborhood"),
                    city: text(data, "city"),
                    state: text(data, "state"),
                    postalCode: text(data, "postalCode"),
                    areaSquareMeters: text(data, "areaSquareMeters"),
                    bedrooms: text(data, "bedrooms"),
                    bathrooms: text(data, "bathrooms"),
                    parkingSpaces: text(data, "parkingSpaces"),
                    registry: text(data, "registry"),
                    furnished: data.get("furnished") === "on",
                    acquisitionDate: text(data, "acquisitionDate"),
                    acquisitionCostCents: nullableMoney(data, "acquisitionCost"),
                    currentValueCents: nullableMoney(data, "currentValue"),
                  },
            counterpartyMode,
            counterparty:
              counterpartyMode === "EXISTING"
                ? { mode: "EXISTING", counterpartyId: text(data, "counterpartyId") }
                : {
                    mode: "NEW",
                    partyType: debtorType,
                    identifier: debtorType === "PERSON" ? text(data, "cpf") : cnpj,
                    displayName:
                      debtorType === "PERSON"
                        ? personName.trim()
                        : companyTradeName.trim() || companyName.trim(),
                    legalName: debtorType === "LEGAL_ENTITY" ? companyName.trim() : "",
                    tradeName: debtorType === "LEGAL_ENTITY" ? companyTradeName.trim() : "",
                    billingPhone: text(data, "billingPhone"),
                    billingEmail: text(data, "billingEmail"),
                    metadata: company
                      ? {
                          companyProfile: companyProfileForStorage(company),
                          companyProfileSource: "eva-public-data",
                          companyProfileMetadata: companyMetadata ?? {},
                        }
                      : {
                          companyNameSource: manualCompanyEntry ? "USER_SUPPLIED" : undefined,
                        },
                  },
            lease: {
              monthlyRentCents: money(data, "monthlyRent"),
              securityDepositCents: nullableMoney(data, "securityDeposit") || "0",
              guaranteeType: text(data, "guaranteeType"),
              startsAt: text(data, "startsAt"),
              endsAt: text(data, "endsAt"),
              dueDay: Number(text(data, "dueDay")),
              firstDueDate: text(data, "firstDueDate"),
              adjustmentMode: text(data, "adjustmentMode"),
              adjustmentIndex: text(data, "adjustmentIndex"),
              ...chargeTermsPayload(resolveChargeTerms(rentalConditions, "rental")),
            },
          };
          break;
        case "vehicle-rental":
          payload = {
            assetId: text(data, "assetId"),
            counterpartyId: text(data, "counterpartyId"),
            driverCounterpartyId: text(data, "counterpartyId"),
            rentalAmountCents: money(data, "rentalAmount"),
            securityDepositCents: nullableMoney(data, "securityDeposit") || "0",
            frequency: text(data, "frequency"),
            startsAt: text(data, "startsAt"),
            endsAt: text(data, "endsAt"),
            dueDay: Number(text(data, "dueDay")),
            firstDueDate: text(data, "firstDueDate"),
            startMileage: Number(text(data, "startMileage") || 0),
            mileageLimitPerPeriod: text(data, "mileageLimitPerPeriod"),
            excessMileageAmountCents: nullableMoney(data, "excessMileageAmount"),
            rideHailingPlatform: text(data, "rideHailingPlatform"),
            maintenanceResponsibility: text(data, "maintenanceResponsibility"),
            insuranceResponsibility: text(data, "insuranceResponsibility"),
            trafficFineResponsibility: "DRIVER",
            ...chargeTermsPayload(resolveChargeTerms(rentalConditions, "rental")),
          };
          break;
        case "expense":
          payload = {
            assetId: text(data, "assetId"),
            category: text(data, "category"),
            description: text(data, "description"),
            amountCents: money(data, "amount"),
            dueDate: text(data, "dueDate"),
            status: "OPEN",
          };
          break;
      }

      await invokeAssetOperation(meta.action, tenant.slug, payload);
      // As listas (vendas, locações, patrimônio, clientes, estoque) buscam de novo.
      await Promise.all(
        [
          ["assets"],
          ["asset-customers"],
          ["vehicle-sales"],
          ["vehicle-rentals"],
          ["property-leases"],
          ["asset-receivables"],
          ["asset-contracts"],
          ["asset-dashboard"],
          inventoryQueryKey(tenant.slug),
        ].map((queryKey) => queryClient.invalidateQueries({ queryKey })),
      );
      toast.success(
        import.meta.env.VITE_USE_MOCKS === "true"
          ? "Operação criada no modo demonstrativo."
          : "Operação registrada com sucesso.",
      );
      navigate(meta.returnTo);
    } catch (error) {
      toast.error(error instanceof Error ? error.message : "Não foi possível salvar.");
    } finally {
      setSubmitting(false);
    }
  }

  if (!allowed) return <Navigate to="/" replace />;

  return (
    <div className="page-stack">
      <Link className="back-link" to={meta.returnTo}>
        <ArrowLeft size={16} /> Voltar
      </Link>
      <Card title={meta.title} description={meta.description}>
        <form className="operation-form" onSubmit={(event) => void handleSubmit(event)}>
          {type === "counterparty" && (
            <div className="form-grid">
              <Field label="Nome ou razão social">
                <input name="displayName" required />
              </Field>
              <Field label="CPF ou CNPJ">
                <input name="identifier" inputMode="numeric" required />
              </Field>
              <Field label="Razão social">
                <input name="legalName" />
              </Field>
              <Field label="Nome fantasia">
                <input name="tradeName" />
              </Field>
              <Field label="WhatsApp de cobrança">
                <input name="billingPhone" inputMode="tel" />
              </Field>
              <Field label="E-mail de cobrança">
                <input name="billingEmail" type="email" />
              </Field>
              <Field label="Código externo">
                <input name="externalReference" />
              </Field>
            </div>
          )}

          {type === "vehicle" && (
            <div className="form-grid">
              <Field label="Código interno">
                <input name="code" required />
              </Field>
              <Field label="Descrição">
                <input name="name" required />
              </Field>
              <Field label="Placa">
                <input name="plate" />
              </Field>
              <Field label="RENAVAM">
                <input name="renavam" />
              </Field>
              <Field label="Chassi">
                <input name="chassis" />
              </Field>
              <Field label="Marca">
                <input name="make" required />
              </Field>
              <Field label="Modelo">
                <input name="model" required />
              </Field>
              <Field label="Versão">
                <input name="trim" />
              </Field>
              <Field label="Ano fabricação">
                <input name="manufactureYear" type="number" required />
              </Field>
              <Field label="Ano modelo">
                <input name="modelYear" type="number" required />
              </Field>
              <Field label="Cor">
                <input name="color" />
              </Field>
              <Field label="Combustível">
                <input name="fuel" />
              </Field>
              <Field label="Uso">
                <select name="usageType">
                  <option value="STOCK">Estoque</option>
                  <option value="RIDE_HAILING">Motorista de aplicativo</option>
                  <option value="PRIVATE">Uso próprio</option>
                  <option value="OTHER">Outro</option>
                </select>
              </Field>
              <Field label="Quilometragem">
                <input name="mileage" type="number" min="0" defaultValue="0" />
              </Field>
              <Field label="Data da aquisição">
                <input name="acquisitionDate" type="date" />
              </Field>
              <Field label="Custo de aquisição">
                <input name="acquisitionCost" placeholder="0,00" />
              </Field>
              <Field label="Valor atual">
                <input name="currentValue" placeholder="0,00" />
              </Field>
            </div>
          )}

          {type === "property" && (
            <div className="form-grid">
              <Field label="Código interno">
                <input name="code" required />
              </Field>
              <Field label="Descrição">
                <input name="name" required />
              </Field>
              <Field label="Tipo">
                <select name="propertyType">
                  <option value="HOUSE">Casa</option>
                  <option value="APARTMENT">Apartamento</option>
                  <option value="COMMERCIAL">Comercial</option>
                  <option value="LAND">Terreno</option>
                  <option value="WAREHOUSE">Barracão</option>
                  <option value="OTHER">Outro</option>
                </select>
              </Field>
              <Field label="Matrícula">
                <input name="registry" />
              </Field>
              <Field label="Rua">
                <input name="street" required />
              </Field>
              <Field label="Número">
                <input name="number" />
              </Field>
              <Field label="Complemento">
                <input name="complement" />
              </Field>
              <Field label="Bairro">
                <input name="neighborhood" />
              </Field>
              <Field label="Cidade">
                <input name="city" required />
              </Field>
              <Field label="Estado">
                <input name="state" maxLength={2} required />
              </Field>
              <Field label="CEP">
                <input name="postalCode" />
              </Field>
              <Field label="Área m²">
                <input name="areaSquareMeters" />
              </Field>
              <Field label="Quartos">
                <input name="bedrooms" type="number" min="0" />
              </Field>
              <Field label="Banheiros">
                <input name="bathrooms" type="number" min="0" />
              </Field>
              <Field label="Vagas">
                <input name="parkingSpaces" type="number" min="0" />
              </Field>
              <Field label="Mobiliado">
                <input name="furnished" type="checkbox" />
              </Field>
              <Field label="Data da aquisição">
                <input name="acquisitionDate" type="date" />
              </Field>
              <Field label="Custo de aquisição">
                <input name="acquisitionCost" placeholder="0,00" />
              </Field>
              <Field label="Valor atual">
                <input name="currentValue" placeholder="0,00" />
              </Field>
            </div>
          )}

          {type === "vehicle-sale" && (
            <>
              <div className="form-grid">
                <CommonAgreementFields
                  vehiclesOnly
                  availableOnly
                  assetValue={selectedAssetId}
                  onAssetChange={setSelectedAssetId}
                  assetHint={assetHint}
                />
                <Field
                  label="Preço da venda"
                  hint={
                    suggestedPriceText
                      ? `Preço anunciado no estoque: R$ ${suggestedPriceText}. Pode alterar.`
                      : undefined
                  }
                >
                  <input
                    name="salePrice"
                    inputMode="decimal"
                    placeholder="58.000,00"
                    required
                    value={salePriceText}
                    onChange={(event) => setSalePriceText(event.target.value)}
                  />
                </Field>
              </div>
              <PaymentConditionsSection
                variant="sale"
                value={saleConditions}
                onChange={setSaleConditions}
                salePriceText={salePriceText}
                suggestionNote={suggestionNote}
              />
            </>
          )}

          {type === "property-lease" && (
            <div className="form-grid">
              <Field label="Imóvel">
                <select
                  value={propertyMode}
                  onChange={(event) => {
                    const nextPropertyMode = event.target.value as "NEW" | "EXISTING";
                    invalidateCompanyLookup({
                      ...lookupContext.current,
                      propertyMode: nextPropertyMode,
                    });
                    setCompany(null);
                    setCompanyMetadata(null);
                    setCompanyName("");
                    setCompanyTradeName("");
                    setLookupError("");
                    setManualCompanyEntry(false);
                    setPropertyMode(nextPropertyMode);
                  }}
                >
                  <option value="NEW">Cadastrar um novo imóvel</option>
                  <option value="EXISTING">Selecionar imóvel cadastrado</option>
                </select>
              </Field>
              {propertyMode === "EXISTING" ? (
                <CommonAgreementFields propertiesOnly availableOnly includeCounterparty={false} />
              ) : (
                <>
                  <Field label="Nome do imóvel">
                    <input name="propertyName" placeholder="Casa da Rua das Flores" required />
                  </Field>
                  <Field
                    label="Código interno"
                    hint="Opcional. Geramos um código se deixar em branco."
                  >
                    <input name="propertyCode" />
                  </Field>
                  <Field label="Tipo de imóvel">
                    <select name="propertyType" defaultValue="HOUSE">
                      <option value="HOUSE">Casa</option>
                      <option value="APARTMENT">Apartamento</option>
                      <option value="COMMERCIAL">Comercial</option>
                      <option value="LAND">Terreno</option>
                      <option value="WAREHOUSE">Barracão</option>
                      <option value="OTHER">Outro</option>
                    </select>
                  </Field>
                  <Field label="Rua">
                    <input name="street" required />
                  </Field>
                  <Field label="Número">
                    <input name="number" />
                  </Field>
                  <Field label="Complemento">
                    <input name="complement" />
                  </Field>
                  <Field label="Bairro">
                    <input name="neighborhood" />
                  </Field>
                  <Field label="Cidade">
                    <input name="city" required />
                  </Field>
                  <Field label="Estado">
                    <input name="state" maxLength={2} required />
                  </Field>
                  <Field label="CEP">
                    <input name="postalCode" inputMode="numeric" />
                  </Field>
                  <Field label="Matrícula">
                    <input name="registry" />
                  </Field>
                  <Field label="Área (m²)">
                    <input name="areaSquareMeters" inputMode="decimal" />
                  </Field>
                  <Field label="Quartos">
                    <input name="bedrooms" type="number" min="0" />
                  </Field>
                  <Field label="Banheiros">
                    <input name="bathrooms" type="number" min="0" />
                  </Field>
                  <Field label="Vagas de garagem">
                    <input name="parkingSpaces" type="number" min="0" />
                  </Field>
                  <Field label="Mobiliado">
                    <input name="furnished" type="checkbox" />
                  </Field>
                  <Field label="Data de aquisição">
                    <input name="acquisitionDate" type="date" />
                  </Field>
                  <Field label="Custo de aquisição">
                    <input name="acquisitionCost" placeholder="0,00" />
                  </Field>
                  <Field label="Valor atual">
                    <input name="currentValue" placeholder="0,00" />
                  </Field>
                </>
              )}

              <Field label="Devedor / locatário">
                <select
                  value={counterpartyMode}
                  onChange={(event) => {
                    const nextCounterpartyMode = event.target.value as "NEW" | "EXISTING";
                    invalidateCompanyLookup({
                      ...lookupContext.current,
                      counterpartyMode: nextCounterpartyMode,
                    });
                    setCompany(null);
                    setCompanyMetadata(null);
                    setCompanyName("");
                    setCompanyTradeName("");
                    setLookupError("");
                    setManualCompanyEntry(false);
                    setCounterpartyMode(nextCounterpartyMode);
                  }}
                >
                  <option value="NEW">Cadastrar ou atualizar devedor</option>
                  <option value="EXISTING">Selecionar devedor cadastrado</option>
                </select>
              </Field>
              {counterpartyMode === "EXISTING" ? (
                <CommonAgreementFields
                  includeAsset={false}
                  includeCounterparty
                  counterpartyLabel="Devedor / locatário"
                />
              ) : (
                <>
                  <Field label="Tipo de pessoa">
                    <select
                      value={debtorType}
                      onChange={(event) => {
                        const nextDebtorType = event.target.value as "PERSON" | "LEGAL_ENTITY";
                        invalidateCompanyLookup({
                          ...lookupContext.current,
                          debtorType: nextDebtorType,
                        });
                        setDebtorType(nextDebtorType);
                        setCompany(null);
                        setCompanyMetadata(null);
                        setCompanyName("");
                        setCompanyTradeName("");
                        setPersonName("");
                        setLookupError("");
                        setManualCompanyEntry(false);
                      }}
                    >
                      <option value="PERSON">Pessoa física</option>
                      <option value="LEGAL_ENTITY">Pessoa jurídica</option>
                    </select>
                  </Field>
                  {debtorType === "PERSON" ? (
                    <>
                      <Field label="Nome completo">
                        <input
                          name="displayName"
                          value={personName}
                          onChange={(event) => setPersonName(event.target.value)}
                          required
                        />
                      </Field>
                      <Field label="CPF">
                        <input name="cpf" inputMode="numeric" required />
                      </Field>
                    </>
                  ) : (
                    <>
                      <div className="company-lookup-control">
                        <Field label="CNPJ">
                          <input
                            name="identifier"
                            inputMode="text"
                            autoCapitalize="characters"
                            maxLength={18}
                            value={cnpj}
                            onChange={(event) => {
                              const nextCnpj = event.target.value;
                              invalidateCompanyLookup({
                                ...lookupContext.current,
                                cnpj: nextCnpj,
                              });
                              setCnpj(nextCnpj);
                              setCompany(null);
                              setCompanyMetadata(null);
                              setCompanyName("");
                              setCompanyTradeName("");
                              setLookupError("");
                              setManualCompanyEntry(false);
                            }}
                            required
                          />
                        </Field>
                        <Button
                          type="button"
                          variant="secondary"
                          disabled={lookupLoading || cnpj.replace(/[^a-z0-9]/gi, "").length !== 14}
                          onClick={() => void handleCnpjLookup()}
                        >
                          {lookupLoading ? (
                            <LoaderCircle className="spin" size={16} />
                          ) : (
                            <Search size={16} />
                          )}
                          Consultar CNPJ
                        </Button>
                      </div>
                      {lookupError && !manualCompanyEntry && (
                        <div
                          className="company-lookup-result company-lookup-fallback"
                          role="status"
                        >
                          <span>{lookupError}</span>
                          <Button
                            type="button"
                            variant="secondary"
                            onClick={() => setManualCompanyEntry(true)}
                          >
                            Preencher dados manualmente
                          </Button>
                        </div>
                      )}
                      {manualCompanyEntry && (
                        <small className="company-lookup-warning">
                          Os dados serão identificados como informados pelo gestor.
                        </small>
                      )}
                      <Field label="Razão social">
                        <input
                          name="legalName"
                          value={companyName}
                          onChange={(event) => setCompanyName(event.target.value)}
                          readOnly={!company && !manualCompanyEntry}
                          required
                        />
                      </Field>
                      <Field label="Nome fantasia">
                        <input
                          name="tradeName"
                          value={companyTradeName}
                          onChange={(event) => setCompanyTradeName(event.target.value)}
                          readOnly={!company && !manualCompanyEntry}
                        />
                      </Field>
                      {company && (
                        <div className="company-lookup-result" aria-live="polite">
                          <strong>
                            {company.legal_name || company.trade_name || "Empresa consultada"}
                          </strong>
                          <span>
                            {company.registration_status
                              ? `Situação: ${company.registration_status}`
                              : ""}
                            {company.opened_at ? ` · Abertura: ${company.opened_at}` : ""}
                          </span>
                          {company.primary_activity != null && (
                            <span>
                              Atividade principal: {formatCompanyActivity(company.primary_activity)}
                            </span>
                          )}
                          {company.address && (
                            <span>
                              Endereço cadastral: {summarizeCompanyFields(company.address)}
                            </span>
                          )}
                          {company.legal_nature && (
                            <span>Natureza jurídica: {company.legal_nature}</span>
                          )}
                          {company.size && <span>Porte: {company.size}</span>}
                          {company.secondary_activities?.length ? (
                            <span>
                              {company.secondary_activities.length} atividade(s) secundária(s)
                              consultada(s)
                            </span>
                          ) : null}
                          {company.tax && (
                            <details>
                              <summary>Ver informações fiscais adicionais</summary>
                              <span>{summarizeCompanyFields(company.tax)}</span>
                            </details>
                          )}
                          <small>
                            Revise os dados consultados. A consulta não salva o cadastro.
                          </small>
                          <small>
                            Fonte: {companyLookupSource(companyMetadata)}
                            {companyLookupRetrievedAt(companyMetadata)
                              ? ` · Consulta: ${companyLookupRetrievedAt(companyMetadata)}`
                              : ""}
                          </small>
                          {companyMetadata?.freshness_class === "STALE_ALLOWED" && (
                            <small className="company-lookup-warning">
                              A fonte sinalizou dados possivelmente desatualizados. Confirme antes
                              de salvar.
                            </small>
                          )}
                          {!!companyMetadata?.warnings?.length &&
                            companyMetadata.freshness_class !== "STALE_ALLOWED" && (
                              <small className="company-lookup-warning">
                                A consulta retornou avisos. Confira os dados antes de salvar.
                              </small>
                            )}
                        </div>
                      )}
                    </>
                  )}
                  <Field
                    label="Celular / WhatsApp do devedor"
                    hint="Use DDD e número celular. Ex.: (41) 99999-9999."
                  >
                    <input name="billingPhone" inputMode="tel" type="tel" required />
                  </Field>
                  <Field label="E-mail de cobrança (opcional)">
                    <input name="billingEmail" type="email" />
                  </Field>
                </>
              )}
              <Field label="Aluguel mensal">
                <input name="monthlyRent" placeholder="1.850,00" required />
              </Field>
              <Field label="Caução">
                <input name="securityDeposit" placeholder="1.850,00" />
              </Field>
              <Field label="Garantia">
                <select name="guaranteeType">
                  <option value="NONE">Sem garantia</option>
                  <option value="DEPOSIT">Caução</option>
                  <option value="GUARANTOR">Fiador</option>
                  <option value="INSURANCE">Seguro-fiança</option>
                </select>
              </Field>
              <Field label="Início">
                <input name="startsAt" type="date" required />
              </Field>
              <Field label="Fim">
                <input name="endsAt" type="date" />
              </Field>
              <Field label="Dia de vencimento">
                <input name="dueDay" type="number" min="1" max="28" defaultValue="10" required />
              </Field>
              <Field label="Primeiro vencimento">
                <input name="firstDueDate" type="date" required />
              </Field>
              <Field label="Reajuste">
                <select name="adjustmentMode">
                  <option value="INDEX">Índice</option>
                  <option value="FIXED">Fixo</option>
                  <option value="MANUAL">Manual</option>
                </select>
              </Field>
              <Field label="Índice">
                <input name="adjustmentIndex" defaultValue="IPCA" />
              </Field>
            </div>
          )}
          {type === "property-lease" && (
            <PaymentConditionsSection
              variant="rental"
              value={rentalConditions}
              onChange={setRentalConditions}
              suggestionNote={suggestionNote}
            />
          )}

          {type === "vehicle-rental" && (
            <div className="form-grid">
              <CommonAgreementFields
                vehiclesOnly
                availableOnly
                assetValue={selectedAssetId}
                onAssetChange={setSelectedAssetId}
                assetHint={assetHint}
              />
              <Field label="Valor da locação">
                <input name="rentalAmount" placeholder="650,00" required />
              </Field>
              <Field label="Caução">
                <input name="securityDeposit" placeholder="1.300,00" />
              </Field>
              <Field label="Frequência">
                <select name="frequency">
                  <option value="WEEKLY">Semanal</option>
                  <option value="MONTHLY">Mensal</option>
                  <option value="DAILY">Diária</option>
                </select>
              </Field>
              <Field label="Início">
                <input name="startsAt" type="date" required />
              </Field>
              <Field label="Fim">
                <input name="endsAt" type="date" />
              </Field>
              <Field label="Dia de vencimento">
                <input name="dueDay" type="number" min="1" max="28" defaultValue="5" required />
              </Field>
              <Field label="Primeiro vencimento">
                <input name="firstDueDate" type="date" required />
              </Field>
              <Field label="Quilometragem inicial">
                <input name="startMileage" type="number" min="0" defaultValue="0" />
              </Field>
              <Field label="Limite por período">
                <input name="mileageLimitPerPeriod" type="number" min="0" />
              </Field>
              <Field label="Excedente por km">
                <input name="excessMileageAmount" placeholder="1,00" />
              </Field>
              <Field label="Plataforma">
                <input name="rideHailingPlatform" defaultValue="UBER" />
              </Field>
              <Field label="Manutenção">
                <select name="maintenanceResponsibility">
                  <option value="OWNER">Proprietário</option>
                  <option value="DRIVER">Motorista</option>
                  <option value="SHARED">Compartilhada</option>
                </select>
              </Field>
              <Field label="Seguro">
                <select name="insuranceResponsibility">
                  <option value="OWNER">Proprietário</option>
                  <option value="DRIVER">Motorista</option>
                  <option value="SHARED">Compartilhado</option>
                </select>
              </Field>
            </div>
          )}
          {type === "vehicle-rental" && (
            <PaymentConditionsSection
              variant="rental"
              value={rentalConditions}
              onChange={setRentalConditions}
              suggestionNote={suggestionNote}
            />
          )}

          {type === "expense" && (
            <div className="form-grid">
              <CommonAgreementFields includeCounterparty={false} />
              <Field label="Categoria">
                <select name="category">
                  <option value="MAINTENANCE">Manutenção</option>
                  <option value="INSURANCE">Seguro</option>
                  <option value="TAX">Imposto</option>
                  <option value="LICENSING">Licenciamento</option>
                  <option value="CONDOMINIUM">Condomínio</option>
                  <option value="PROPERTY_TAX">IPTU</option>
                  <option value="REPAIR">Reparo</option>
                  <option value="FINE">Multa</option>
                  <option value="OTHER">Outro</option>
                </select>
              </Field>
              <Field label="Descrição">
                <input name="description" required />
              </Field>
              <Field label="Valor">
                <input name="amount" placeholder="0,00" required />
              </Field>
              <Field label="Vencimento">
                <input name="dueDate" type="date" />
              </Field>
            </div>
          )}

          <div className="card-actions">
            <Button variant="secondary" type="button" onClick={() => navigate(meta.returnTo)}>
              Cancelar
            </Button>
            <Button disabled={submitting} type="submit">
              <Save size={16} />
              {submitting ? "Salvando..." : "Salvar"}
            </Button>
          </div>
        </form>
      </Card>
    </div>
  );
}
