import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { CancelledSalesNote } from "@/components/eva/bank/CancelledSalesNote";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  bankStatusLabel,
  bankStatusTone,
  fetchBankAccount,
  PIX_KEY_TYPE_LABELS,
  savePixKey,
  validatePixKey,
  type PixKeyType,
} from "@/lib/eva/bank";

/** Conta para receber comissão (flag eva.bank_payouts). Desligada, o pai nem monta o cartão. */
export function SellerBankCard() {
  const queryClient = useQueryClient();
  const account = useQuery({
    queryKey: ["eva-bank-my-account"],
    queryFn: fetchBankAccount,
    retry: false,
  });
  const [type, setType] = useState<PixKeyType>("cpf");
  const [value, setValue] = useState("");
  const [editing, setEditing] = useState(false);
  const [message, setMessage] = useState<string | null>(null);

  const save = useMutation({
    mutationFn: () => savePixKey(type, value),
    onSuccess: () => {
      setValue("");
      setEditing(false);
      setMessage("Chave Pix salva.");
      void queryClient.invalidateQueries({ queryKey: ["eva-bank-my-account"] });
    },
    onError: () => setMessage("Não foi possível salvar a chave. Confira os dados e tente de novo."),
  });

  const submit = () => {
    const problem = validatePixKey(type, value);
    if (problem) {
      setMessage(problem);
      return;
    }
    setMessage(null);
    save.mutate();
  };

  const data = account.data;
  const showForm = editing || (data ? !data.pixKeyMasked : false);

  return (
    <GlassCard className="space-y-4 p-5 sm:p-6">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 className="text-lg font-semibold">Receber minha comissão</h2>
          <p className="text-sm text-muted-foreground">
            Cadastre a chave Pix onde você quer receber. Depois de salva, ela aparece só em parte.
          </p>
        </div>
        {data ? (
          <StatusBadge tone={bankStatusTone(data.status)}>
            {bankStatusLabel(data.status)}
          </StatusBadge>
        ) : null}
      </div>

      {account.isLoading ? (
        <div className="h-10 animate-pulse rounded-lg bg-muted" aria-label="Carregando conta" />
      ) : account.isError ? (
        <div className="flex flex-wrap items-center gap-3 text-sm">
          <span className="text-muted-foreground">Não foi possível carregar sua conta agora.</span>
          <Button size="sm" variant="outline" onClick={() => void account.refetch()}>
            Tentar novamente
          </Button>
        </div>
      ) : (
        <>
          {data?.pixKeyMasked && !editing ? (
            <div className="flex flex-wrap items-center gap-3 text-sm">
              <span>
                Chave Pix: <strong>{data.pixKeyMasked}</strong>
              </span>
              <Button size="sm" variant="outline" onClick={() => setEditing(true)}>
                Trocar chave
              </Button>
            </div>
          ) : null}

          {showForm ? (
            <div className="grid gap-3 sm:grid-cols-[12rem_minmax(0,1fr)_auto] sm:items-end">
              <div className="space-y-1.5">
                <Label htmlFor="bank-pix-type">Tipo da chave</Label>
                <select
                  id="bank-pix-type"
                  value={type}
                  onChange={(event) => setType(event.target.value as PixKeyType)}
                  className="h-10 w-full rounded-lg border border-input bg-background px-3 text-sm"
                >
                  {(Object.keys(PIX_KEY_TYPE_LABELS) as PixKeyType[]).map((key) => (
                    <option key={key} value={key}>
                      {PIX_KEY_TYPE_LABELS[key]}
                    </option>
                  ))}
                </select>
              </div>
              <div className="space-y-1.5">
                <Label htmlFor="bank-pix-key">Chave Pix</Label>
                <Input
                  id="bank-pix-key"
                  value={value}
                  autoComplete="off"
                  onChange={(event) => setValue(event.target.value)}
                />
              </div>
              <Button onClick={submit} disabled={save.isPending}>
                Salvar chave
              </Button>
            </div>
          ) : null}
        </>
      )}

      {data ? <CancelledSalesNote account={data} /> : null}

      {message ? (
        <p role="status" className="text-sm">
          {message}
        </p>
      ) : null}
    </GlassCard>
  );
}
