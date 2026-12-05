import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { Info, Plus } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds";
import {
  carregarArvore,
  prepararBibliotecaInicial,
} from "@/lib/eva/campaigns/message-library-client";
import { AmostraMensagens } from "./AmostraMensagens";
import { AprendizadoPainel } from "./AprendizadoPainel";
import { ArvoreMensagens } from "./ArvoreMensagens";
import { chaveArvore, useAcao } from "./uso-biblioteca";
import { SegmentosPainel } from "./SegmentosPainel";

type Painel = "mensagens" | "segmentos" | "aprendizado";

function Aviso({ children }: { children: React.ReactNode }) {
  return (
    <p className="flex items-start gap-2 rounded-lg border border-border/60 bg-muted/40 p-3 text-sm text-muted-foreground">
      <Info className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
      <span>{children}</span>
    </p>
  );
}

/** Aba "Biblioteca de mensagens" de Campanhas: árvore de peças, segmentos e aprendizado. */
export function BibliotecaMensagens({
  empresaId,
  userId,
}: {
  empresaId: string;
  userId: string | null;
}) {
  const [painel, setPainel] = useState<Painel>("mensagens");
  const [amostra, setAmostra] = useState<string | null>(null);
  const { ocupado, executar } = useAcao(empresaId);
  const consulta = useQuery({
    queryKey: chaveArvore(empresaId),
    queryFn: () => carregarArvore(empresaId),
  });

  if (consulta.isLoading) return <LoadingState rows={3} label="Carregando a biblioteca" />;
  if (consulta.error || !consulta.data) {
    return (
      <ErrorDataState
        title="Não foi possível carregar a biblioteca"
        onRetry={() => void consulta.refetch()}
      />
    );
  }

  const arvore = consulta.data;
  const vazia = arvore.segmentos.length === 0 && arvore.pecas.length === 0;

  return (
    <div className="space-y-4">
      {!arvore.podeEditar ? (
        <Aviso>Você pode ver; só a Diretoria e o gestor de marketing editam.</Aviso>
      ) : null}
      {!arvore.ligado ? (
        <Aviso>
          A biblioteca ainda não está ligada para envios; você já pode preparar as peças.
        </Aviso>
      ) : null}

      {vazia && painel !== "segmentos" ? (
        <EmptyDataState
          title="A biblioteca está vazia"
          description={
            arvore.podeEditar
              ? "Comece criando um segmento. Depois escreva as versões de cada mensagem."
              : "Quando a Diretoria ou o gestor de marketing criarem segmentos e mensagens, elas aparecem aqui."
          }
          action={
            arvore.podeEditar ? (
              <div className="flex flex-wrap gap-2">
                <Button
                  className="min-h-11"
                  disabled={ocupado}
                  onClick={() =>
                    void executar(
                      () => prepararBibliotecaInicial(empresaId),
                      "Biblioteca inicial preparada. As peças aguardam sua aprovação.",
                    )
                  }
                >
                  {ocupado ? "Preparando…" : "Preparar biblioteca inicial"}
                </Button>
                <Button
                  variant="outline"
                  className="min-h-11"
                  onClick={() => setPainel("segmentos")}
                >
                  <Plus className="mr-1.5 h-4 w-4" aria-hidden /> Criar do zero
                </Button>
              </div>
            ) : undefined
          }
        />
      ) : null}

      {vazia && painel !== "segmentos" ? null : (
        <Tabs value={painel} onValueChange={(valor) => setPainel(valor as Painel)}>
          <TabsList className="grid h-auto w-full grid-cols-3 sm:inline-grid sm:w-auto">
            <TabsTrigger value="mensagens" className="min-h-11 sm:min-h-8">
              Mensagens
            </TabsTrigger>
            <TabsTrigger value="segmentos" className="min-h-11 sm:min-h-8">
              Segmentos
            </TabsTrigger>
            <TabsTrigger value="aprendizado" className="min-h-11 sm:min-h-8">
              Aprendizado
            </TabsTrigger>
          </TabsList>
          <TabsContent value="mensagens" className="mt-4">
            <ArvoreMensagens
              arvore={arvore}
              empresaId={empresaId}
              userId={userId}
              onVerAmostra={setAmostra}
            />
          </TabsContent>
          <TabsContent value="segmentos" className="mt-4">
            <SegmentosPainel arvore={arvore} empresaId={empresaId} onVerAmostra={setAmostra} />
          </TabsContent>
          <TabsContent value="aprendizado" className="mt-4">
            <AprendizadoPainel arvore={arvore} empresaId={empresaId} />
          </TabsContent>
        </Tabs>
      )}

      {amostra ? (
        <AmostraMensagens arvore={arvore} slug={amostra} onFechar={() => setAmostra(null)} />
      ) : null}
    </div>
  );
}
