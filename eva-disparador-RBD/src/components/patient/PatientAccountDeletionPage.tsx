import { PatientAuthLayout } from "@/components/patient/PatientAuthLayout";
import { PATIENT_PRIVACY_POLICY_PATH } from "@/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE_PATH } from "@/lib/patient-terms-of-use";

export const PATIENT_ACCOUNT_DELETION_PATH = "/excluir-conta";
export const PATIENT_ACCOUNT_DELETION_EMAIL = "juridico@mobimedical.com.br";
export const PATIENT_ACCOUNT_DELETION_WHATSAPP_URL = `https://wa.me/554197264160?text=${encodeURIComponent(
  "Olá! Quero pedir a exclusão da minha conta MobiMedical.",
)}`;

/** Public page at /excluir-conta (Google Play account-deletion URL): no session needed. */
export function PatientAccountDeletionPage() {
  return (
    <PatientAuthLayout wide>
      <main className="patient-auth-main">
        <header>
          <p className="text-sm text-muted-foreground">MobiMedical · Portal do paciente</p>
          <h1 className="text-2xl font-semibold">Excluir minha conta MobiMedical</h1>
        </header>
        <article className="space-y-3 text-sm leading-6">
          <h2 className="pt-2 text-base font-semibold">Pelo aplicativo</h2>
          <ol className="list-decimal space-y-1 pl-5">
            <li>Abra o aplicativo MobiMedical e entre com seu CPF e PIN.</li>
            <li>Vá em Perfil e toque em Excluir minha conta.</li>
            <li>Confirme o pedido. Você recebe a confirmação na tela.</li>
          </ol>
          <h2 className="pt-2 text-base font-semibold">Pelo site</h2>
          <p>
            Entre no Portal do paciente, abra Perfil e, em Privacidade e seus dados, use Excluir
            minha conta.
          </p>
          <h2 className="pt-2 text-base font-semibold">Sem acesso ao aplicativo ou ao site</h2>
          <p>
            Fale com a nossa equipe pelo{" "}
            <a className="underline" href={PATIENT_ACCOUNT_DELETION_WHATSAPP_URL} rel="noopener">
              WhatsApp
            </a>{" "}
            ou escreva para{" "}
            <a className="underline" href={`mailto:${PATIENT_ACCOUNT_DELETION_EMAIL}`}>
              {PATIENT_ACCOUNT_DELETION_EMAIL}
            </a>
            , informando seu nome e CPF. Podemos pedir uma confirmação de identidade.
          </p>
          <h2 className="pt-2 text-base font-semibold">O que acontece com o seu pedido</h2>
          <ul className="list-disc space-y-1 pl-5">
            <li>O pedido é sempre aceito. Um valor em aberto nunca impede a exclusão.</li>
            <li>
              O pedido fica registrado e a tela mostra como ele ficou. Até a conclusão, sua conta
              continua ativa; o acesso só deixa de existir depois que o pedido for tratado, no prazo
              da nossa Política de Privacidade.
            </li>
            <li>
              Com valor em aberto, mostramos o valor na tela, incluindo a multa de cancelamento se o
              plano estiver na fidelidade. Os dados da dívida ficam guardados pelo tempo necessário.
            </li>
            <li>Depois de concluída, a exclusão não pode ser desfeita.</li>
          </ul>
          <h2 className="pt-2 text-base font-semibold">O que acontece com seus dados</h2>
          <ul className="list-disc space-y-1 pl-5">
            <li>
              O prontuário e os registros de atendimento ficam guardados por 20 anos, como a lei
              exige para dados de saúde.
            </li>
            <li>Os registros financeiros e fiscais ficam guardados pelo prazo da legislação.</li>
            <li>
              Os demais dados pessoais (como contato e preferências) são anonimizados ou apagados
              quando o pedido é concluído.
            </li>
            <li>Obrigações legais e financeiras em aberto continuam valendo.</li>
          </ul>
        </article>
        <nav aria-label="Links do portal" className="patient-auth-links">
          <a href={PATIENT_PRIVACY_POLICY_PATH}>Política de Privacidade</a>
          <a href={PATIENT_TERMS_OF_USE_PATH}>Termos de Uso</a>
          <a href="/login">Ir para o Portal do paciente</a>
        </nav>
      </main>
    </PatientAuthLayout>
  );
}
