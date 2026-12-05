import { describe, expect, it } from "vitest";
import { parseClinicReturn, patientPortalRecoveryUrl } from "@/lib/patient-clinic-return";

describe("patient clinic return helpers", () => {
  it.each(["CANCELED", "CANCELLED", "canceled"])(
    "treats %s as a canceled return without claiming clinical completion",
    (status) => {
      expect(parseClinicReturn(`?consultation_code=PA123&status=${status}`)).toMatchObject({
        kind: "canceled",
        title: "Retorno do atendimento",
        message:
          "O serviço de atendimento informou que esta consulta foi cancelada. Se ainda precisa falar com um médico, solicite um novo atendimento.",
      });
      // The browser return is display-only; it never claims completion.
      expect(parseClinicReturn(`?consultation_code=PA123&status=${status}`)?.message).not.toMatch(
        /concluída|realizada/,
      );
    },
  );

  it.each(["ABANDONED", "abandoned"])(
    "treats %s (patient left the queue) as a canceled return that offers a new visit",
    (status) => {
      expect(parseClinicReturn(`?consultation_code=PA123&status=${status}`)).toMatchObject({
        kind: "canceled",
        message: expect.stringContaining("solicite um novo atendimento"),
      });
      expect(parseClinicReturn(`?consultation_code=PA123&status=${status}`)?.message).not.toMatch(
        /concluída|realizada/,
      );
    },
  );

  it("says provider confirmation is still needed for COMPLETED", () => {
    expect(parseClinicReturn("?consultation_code=PA123&status=COMPLETED")).toMatchObject({
      kind: "completed",
      message: expect.stringContaining("ainda precisa confirmar"),
    });
  });

  it("returns neutral guidance for an unrecognized safe status", () => {
    expect(parseClinicReturn("?consultation_code=PA123&status=REVIEWING")).toMatchObject({
      kind: "pending",
      message: expect.stringContaining("ainda não foi confirmado"),
    });
  });

  it.each([
    "?status=CANCELED",
    "?consultation_code=PA-123&status=CANCELED",
    `?consultation_code=${"a".repeat(65)}&status=CANCELED`,
    "?consultation_code=PA123&status=",
    "?consultation_code=PA123&status=CANCELED&status=COMPLETED",
  ])("ignores invalid or ambiguous callback metadata: %s", (search) => {
    expect(parseClinicReturn(search)).toBeNull();
  });

  it("returns a canonical patient portal URL only for the exact CRM hostname", () => {
    expect(
      patientPortalRecoveryUrl(
        "crm.yattatecnologia.com",
        "?consultation_code=PA123&status=CANCELED",
      ),
    ).toBe("https://app.mobimedical.com.br/cliente/saude?consultation_code=PA123&status=CANCELED");
    expect(
      patientPortalRecoveryUrl(
        "crm.yattatecnologia.com.evil.test",
        "?consultation_code=PA123&status=CANCELED",
      ),
    ).toBeNull();
    expect(
      patientPortalRecoveryUrl(
        "other.yattatecnologia.com",
        "?consultation_code=PA123&status=CANCELED",
      ),
    ).toBeNull();
  });

  it("never copies tokens, arbitrary destinations, or invalid callback values", () => {
    expect(
      patientPortalRecoveryUrl(
        "crm.yattatecnologia.com",
        "?consultation_code=PA123&status=COMPLETED&access_token=secret&next=https%3A%2F%2Fevil.test",
      ),
    ).toBe("https://app.mobimedical.com.br/cliente/saude?consultation_code=PA123&status=COMPLETED");
    expect(
      patientPortalRecoveryUrl(
        "crm.yattatecnologia.com",
        "?consultation_code=bad-code&status=CANCELED",
      ),
    ).toBeNull();
  });
});
