import { AgenteEditor } from "./AgenteEditor";
import { CondicaoEditor } from "./CondicaoEditor";
import { EsperaEditor } from "./EsperaEditor";
import { EtapaCrmEditor } from "./EtapaCrmEditor";
import { FimEditor } from "./FimEditor";
import { FinanceiroEditor } from "./FinanceiroEditor";
import { GatilhoEditor } from "./GatilhoEditor";
import { HumanoEditor } from "./HumanoEditor";
import { IntencaoEditor } from "./IntencaoEditor";
import { MensagemEditor } from "./MensagemEditor";
import { VendedorEditor } from "./VendedorEditor";
import type { RegistroEditores } from "./tipos";

/** Um editor por tipo de nó. */
export const EDITORES_DE_NO: RegistroEditores = {
  gatilho: GatilhoEditor,
  agente: AgenteEditor,
  mensagem: MensagemEditor,
  espera: EsperaEditor,
  condicao: CondicaoEditor,
  intencao: IntencaoEditor,
  etapa_crm: EtapaCrmEditor,
  financeiro: FinanceiroEditor,
  humano: HumanoEditor,
  vendedor: VendedorEditor,
  fim: FimEditor,
};
