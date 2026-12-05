import { useEffect, useId, useRef, useState } from "react";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import type { CustomerDraft, CustomerFormProps } from "@/lib/eva/vender/contract";
import {
  formatCep,
  formatDocument,
  formatPhoneBr,
  isValidCep,
  isValidDocument,
  normalizeDocument,
  onlyDigits,
} from "@/lib/eva/vender/masks";
import { lookupCep, lookupCnpj } from "@/lib/eva/vender/public-data";

type Field = keyof CustomerDraft;
const AI_MARK = "da IA, confirme";
const LOOKUP_MARK = "da consulta, confirme";

function Mark({ text }: { text: string }) {
  return <span className="ml-2 text-xs font-normal text-foreground">{text}</span>;
}

/**
 * Dados do cliente com máscara e pré-preenchimento. O CNPJ preenche a razão social e o endereço;
 * o CEP preenche cidade e UF. A consulta só acontece com o dígito verificador correto e nunca
 * sobrescreve o que o vendedor já digitou. Se a consulta falhar, o vendedor segue à mão.
 */
export function CustomerForm({
  value,
  onChange,
  kind,
  aiFilled = [],
  disabled,
  phoneLocked = false,
  documentHelp,
}: CustomerFormProps) {
  const id = useId();
  const company = kind === "COMPANY";
  const latest = useRef(value);
  latest.current = value;
  const onChangeRef = useRef(onChange);
  onChangeRef.current = onChange;
  const [looked, setLooked] = useState<readonly Field[]>([]);
  const queried = useRef<string>("");

  const set = (patch: Partial<CustomerDraft>) => onChange({ ...latest.current, ...patch });
  const documentValid = isValidDocument(value.document, kind);
  const documentFull = value.document.length === (company ? 14 : 11);

  useEffect(() => {
    if (!company || !documentValid) return;
    const key = `cnpj:${value.document}`;
    if (queried.current === key) return;
    queried.current = key;
    let cancelled = false;
    void lookupCnpj(value.document).then((info) => {
      if (cancelled || !info) return;
      const current = latest.current;
      const patch: Partial<CustomerDraft> = {};
      const filled: Field[] = [];
      if (!current.companyLegalName.trim()) {
        patch.companyLegalName = info.legalName;
        filled.push("companyLegalName");
      }
      if (!current.city.trim() && info.city) {
        patch.city = info.city;
        filled.push("city");
      }
      if (!current.state.trim() && info.state) {
        patch.state = info.state;
        filled.push("state");
      }
      if (!current.postalCode && info.postalCode) {
        patch.postalCode = info.postalCode;
        filled.push("postalCode");
      }
      if (filled.length === 0) return;
      setLooked((previous) => [...previous, ...filled]);
      onChangeRef.current({ ...current, ...patch });
    });
    return () => {
      cancelled = true;
    };
  }, [company, documentValid, value.document]);

  useEffect(() => {
    if (!isValidCep(value.postalCode)) return;
    const key = `cep:${value.postalCode}`;
    if (queried.current === key) return;
    queried.current = key;
    let cancelled = false;
    void lookupCep(value.postalCode).then((info) => {
      if (cancelled || !info) return;
      const current = latest.current;
      const patch: Partial<CustomerDraft> = {};
      const filled: Field[] = [];
      if (!current.city.trim()) {
        patch.city = info.city;
        filled.push("city");
      }
      if (!current.state.trim()) {
        patch.state = info.state;
        filled.push("state");
      }
      if (filled.length === 0) return;
      setLooked((previous) => [...previous, ...filled]);
      onChangeRef.current({ ...current, ...patch });
    });
    return () => {
      cancelled = true;
    };
  }, [value.postalCode]);

  const mark = (field: Field) =>
    aiFilled.includes(field) ? (
      <Mark text={AI_MARK} />
    ) : looked.includes(field) ? (
      <Mark text={LOOKUP_MARK} />
    ) : null;

  return (
    <div className="grid gap-3 sm:grid-cols-2">
      <div className="grid gap-1">
        <Label htmlFor={`${id}-name`}>
          {company ? "Nome do responsável" : "Nome do cliente"}
          {mark("name")}
        </Label>
        <Input
          className="min-h-11 border-eva-v-border bg-eva-v-surface-sunken"
          id={`${id}-name`}
          autoComplete="name"
          enterKeyHint="next"
          value={value.name}
          disabled={disabled}
          onChange={(event) => set({ name: event.target.value })}
        />
      </div>

      <div className="grid gap-1">
        <Label htmlFor={`${id}-phone`}>
          WhatsApp
          {mark("phone")}
        </Label>
        <Input
          className="min-h-11 border-eva-v-border bg-eva-v-surface-sunken"
          id={`${id}-phone`}
          type="tel"
          inputMode="tel"
          autoComplete="tel"
          enterKeyHint="next"
          readOnly={phoneLocked}
          aria-describedby={phoneLocked ? `${id}-phone-help` : undefined}
          placeholder="(41) 99999-0000"
          value={formatPhoneBr(value.phone)}
          disabled={disabled}
          onChange={(event) => set({ phone: onlyDigits(event.target.value).slice(0, 13) })}
        />
        {phoneLocked ? (
          <p id={`${id}-phone-help`} className="text-xs text-muted-foreground">
            Confirmado no primeiro passo.
          </p>
        ) : null}
      </div>

      <div className="grid gap-1">
        <Label htmlFor={`${id}-document`}>
          {company ? "CNPJ" : "CPF"}
          {mark("document")}
        </Label>
        <Input
          className="min-h-11 border-eva-v-border bg-eva-v-surface-sunken"
          id={`${id}-document`}
          inputMode={company ? "text" : "numeric"}
          autoComplete="off"
          enterKeyHint="next"
          aria-invalid={documentFull && !documentValid}
          aria-describedby={
            documentFull && !documentValid
              ? `${id}-document-error`
              : documentHelp
                ? `${id}-document-help`
                : undefined
          }
          placeholder={company ? "00.000.000/0000-00" : "000.000.000-00"}
          value={formatDocument(value.document, kind)}
          disabled={disabled}
          onChange={(event) => set({ document: normalizeDocument(event.target.value, kind) })}
        />
        {documentHelp && !(documentFull && !documentValid) ? (
          <p id={`${id}-document-help`} className="text-xs text-muted-foreground">
            {documentHelp}
          </p>
        ) : null}
        {documentFull && !documentValid ? (
          <p id={`${id}-document-error`} role="alert" className="text-xs text-destructive">
            {company
              ? "CNPJ inválido. Confira os números."
              : "CPF inválido. Confira os 11 números."}
          </p>
        ) : null}
      </div>

      {company ? (
        <div className="grid gap-1">
          <Label htmlFor={`${id}-legal`}>
            Razão social
            {mark("companyLegalName")}
          </Label>
          <Input
            className="min-h-11 border-eva-v-border bg-eva-v-surface-sunken"
            id={`${id}-legal`}
            autoComplete="organization"
            enterKeyHint="next"
            maxLength={180}
            value={value.companyLegalName}
            disabled={disabled}
            onChange={(event) => set({ companyLegalName: event.target.value })}
          />
        </div>
      ) : null}

      <div className="grid gap-1">
        <Label htmlFor={`${id}-email`}>
          E-mail (opcional)
          {mark("email")}
        </Label>
        <Input
          className="min-h-11 border-eva-v-border bg-eva-v-surface-sunken"
          id={`${id}-email`}
          type="email"
          inputMode="email"
          autoComplete="email"
          enterKeyHint="next"
          value={value.email}
          disabled={disabled}
          onChange={(event) => set({ email: event.target.value.trim() })}
        />
      </div>

      <div className="grid gap-1">
        <Label htmlFor={`${id}-cep`}>
          CEP (opcional)
          {mark("postalCode")}
        </Label>
        <Input
          className="min-h-11 border-eva-v-border bg-eva-v-surface-sunken"
          id={`${id}-cep`}
          inputMode="numeric"
          autoComplete="postal-code"
          enterKeyHint="next"
          placeholder="00000-000"
          value={formatCep(value.postalCode)}
          disabled={disabled}
          onChange={(event) => set({ postalCode: onlyDigits(event.target.value).slice(0, 8) })}
        />
      </div>

      <div className="grid grid-cols-[1fr_5rem] gap-3 sm:col-span-2">
        <div className="grid gap-1">
          <Label htmlFor={`${id}-city`}>
            Cidade
            {mark("city")}
          </Label>
          <Input
            className="min-h-11 border-eva-v-border bg-eva-v-surface-sunken"
            id={`${id}-city`}
            autoComplete="address-level2"
            enterKeyHint="next"
            value={value.city}
            disabled={disabled}
            onChange={(event) => set({ city: event.target.value })}
          />
        </div>
        <div className="grid gap-1">
          <Label htmlFor={`${id}-state`}>
            UF
            {mark("state")}
          </Label>
          <Input
            className="min-h-11 border-eva-v-border bg-eva-v-surface-sunken"
            id={`${id}-state`}
            autoComplete="address-level1"
            enterKeyHint="done"
            maxLength={2}
            value={value.state}
            disabled={disabled}
            onChange={(event) =>
              set({ state: event.target.value.toUpperCase().replace(/[^A-Z]/g, "") })
            }
          />
        </div>
      </div>
    </div>
  );
}
