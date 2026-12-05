import { useRef } from "react";
import { Mic } from "lucide-react";
import { Switch } from "@/components/ui/switch";
import { Textarea } from "@/components/ui/textarea";
import { paraFormatoEditor, previaDaMensagem, trechosWhatsapp } from "@/lib/eva/fluxos/mensagem";
import { VARIAVEIS_MENSAGEM } from "@/lib/eva/fluxos/tipos-no";
import { Aviso, Campo, classeSelect } from "./campo";
import type { EditorProps } from "./tipos";

/** Balão no formato do WhatsApp, com negrito, itálico e riscado. */
export function PreviaWhatsapp({ texto, voz }: { texto: string; voz: boolean }) {
  const final = previaDaMensagem(texto);
  return (
    <div className="rounded-lg bg-muted p-3" data-testid="previa-whatsapp">
      <div className="ml-auto max-w-[85%] rounded-lg rounded-tr-none bg-success/15 px-3 py-2 text-sm text-foreground shadow-sm">
        {voz ? (
          <p className="mb-1 flex items-center gap-1 text-xs opacity-80">
            <Mic className="h-3 w-3" aria-hidden /> Vai como mensagem de voz
          </p>
        ) : null}
        <p className="whitespace-pre-wrap break-words">
          {final
            ? trechosWhatsapp(final).map((t, i) =>
                t.estilo === "negrito" ? (
                  <strong key={i}>{t.texto}</strong>
                ) : t.estilo === "italico" ? (
                  <em key={i}>{t.texto}</em>
                ) : t.estilo === "riscado" ? (
                  <s key={i}>{t.texto}</s>
                ) : (
                  <span key={i}>{t.texto}</span>
                ),
              )
            : "Sua mensagem aparece aqui."}
        </p>
      </div>
    </div>
  );
}

export function MensagemEditor({ config, onChange, erros, dados, binding }: EditorProps) {
  const areaRef = useRef<HTMLTextAreaElement>(null);
  const travadoEmTexto = Boolean(binding);
  const modo: "modelo" | "texto" = !travadoEmTexto && config.template_key ? "modelo" : "texto";
  const canal = String(config.canal ?? "whatsapp");
  const texto = String(config.texto ?? "");
  const modelo = dados.modelos.find((m) => m.chave === config.template_key);
  const textoDaPrevia = modo === "modelo" ? (modelo?.texto ?? "") : texto;

  const inserir = (chave: string) => {
    const el = areaRef.current;
    const trecho = `{${chave}}`;
    const ini = el?.selectionStart ?? texto.length;
    const fim = el?.selectionEnd ?? texto.length;
    onChange({ ...config, texto: texto.slice(0, ini) + trecho + texto.slice(fim) });
    requestAnimationFrame(() => {
      el?.focus();
      el?.setSelectionRange(ini + trecho.length, ini + trecho.length);
    });
  };

  return (
    <div className="space-y-4">
      <Campo id="mensagem-canal" rotulo="Canal">
        <select
          id="mensagem-canal"
          className={classeSelect}
          value={canal}
          onChange={(e) =>
            onChange({
              ...config,
              canal: e.target.value,
              voz: e.target.value === "email" ? false : config.voz,
            })
          }
        >
          <option value="whatsapp">WhatsApp</option>
          <option value="email">E-mail</option>
        </select>
      </Campo>

      {travadoEmTexto ? (
        <Aviso>
          Este texto é o que o sistema envia hoje. Ao salvar, ele muda para todos os clientes.
        </Aviso>
      ) : (
        <Campo id="mensagem-modo" rotulo="Conteúdo">
          <select
            id="mensagem-modo"
            className={classeSelect}
            value={modo}
            onChange={(e) =>
              e.target.value === "modelo"
                ? onChange({
                    ...config,
                    template_key: dados.modelos[0]?.chave ?? "",
                    texto: undefined,
                  })
                : onChange({
                    ...config,
                    template_key: undefined,
                    texto: modelo ? paraFormatoEditor(modelo.texto) : texto,
                  })
            }
          >
            <option value="texto">Escrever o texto</option>
            <option value="modelo" disabled={dados.modelos.length === 0}>
              Usar um modelo pronto
            </option>
          </select>
        </Campo>
      )}

      {modo === "modelo" ? (
        <Campo id="mensagem-modelo" rotulo="Modelo" erro={erros.texto}>
          <select
            id="mensagem-modelo"
            className={classeSelect}
            value={String(config.template_key ?? "")}
            onChange={(e) => onChange({ ...config, template_key: e.target.value })}
          >
            <option value="">Escolha um modelo…</option>
            {dados.modelos.map((m) => (
              <option key={m.chave} value={m.chave}>
                {m.nome}
              </option>
            ))}
          </select>
        </Campo>
      ) : (
        <>
          <Campo
            id="mensagem-texto"
            rotulo="Mensagem"
            erro={erros.texto}
            ajuda={`${texto.length}/1000 caracteres`}
          >
            <Textarea
              id="mensagem-texto"
              ref={areaRef}
              rows={6}
              value={texto}
              onChange={(e) => onChange({ ...config, texto: e.target.value })}
            />
          </Campo>
          <div className="flex flex-wrap gap-1.5" aria-label="Variáveis">
            {VARIAVEIS_MENSAGEM.map((v) => (
              <button
                key={v.chave}
                type="button"
                onClick={() => inserir(v.chave)}
                className="rounded-full border px-2.5 py-1 text-xs hover:bg-muted"
              >
                {`{${v.chave}}`}
              </button>
            ))}
          </div>
        </>
      )}

      <div className="space-y-1.5">
        <p className="text-xs font-medium text-muted-foreground">Prévia no WhatsApp</p>
        <PreviaWhatsapp texto={textoDaPrevia} voz={config.voz === true && canal === "whatsapp"} />
      </div>

      <Campo id="mensagem-voz" rotulo="Enviar como voz (ElevenLabs)" erro={erros.voz}>
        <div className="flex items-center gap-3">
          <Switch
            id="mensagem-voz"
            checked={config.voz === true}
            disabled={canal === "email"}
            onCheckedChange={(v) => onChange({ ...config, voz: v })}
          />
          <span className="text-xs text-muted-foreground">
            {config.voz === true
              ? "Ligada: a mensagem vai em áudio."
              : "Desligada: vai como texto."}
          </span>
        </div>
      </Campo>
      <Aviso>Todo envio respeita a janela das 8h às 20h, o SAIR e o limite por chip.</Aviso>
    </div>
  );
}
