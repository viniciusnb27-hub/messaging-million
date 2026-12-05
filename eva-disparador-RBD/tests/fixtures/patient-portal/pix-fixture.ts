// Local visual fixture only: a fictitious QR-like picture (not a payment code)
// and a BR Code built from obviously fake data, with a valid CRC so the
// portal's own checks (safePatientPix) accept it. Nothing here can be paid.
export const FIXTURE_PIX_PNG_BASE64 =
  "iVBORw0KGgoAAAANSUhEUgAAAOgAAADoAQAAAADN0pXVAAAA/klEQVR42u2YMXLEMAwDsTf3/y/vFZRlXYr0QWw3ElVhCIIkML98rzyvf/v1nTCnSTTmiFTiHaQsuIg70ok3XNlNGOAr8tRCRX53buMUcDlej9r1EK9SvNxXE+KO9OE96IuHbhVXNwkEXOmda2k/ei2hIrsJExOJvXxGHJyL3wzgzvwyMHfpQpTe7iyRgLApPY2pVp8ZzIvWW7Rr9WrkKbjH59Dcj+4NSY/5o5LPF41zrb7O6FGpz1/rQZh5kqsx9eGN7oNx7s6v1f7GnrJEWvP7w9/wm+HVboCJYUmV/8D90Bm2ctG529+4F6Ti/ejwN1jDxvKwpL//Pt5m2+sH/nNw1mPj3UwAAAAASUVORK5CYII=";

function crc16(value: string) {
  let crc = 0xffff;
  for (let index = 0; index < value.length; index += 1) {
    crc ^= value.charCodeAt(index) << 8;
    for (let bit = 0; bit < 8; bit += 1)
      crc = crc & 0x8000 ? ((crc << 1) ^ 0x1021) & 0xffff : (crc << 1) & 0xffff;
  }
  return crc.toString(16).toUpperCase().padStart(4, "0");
}

const body =
  "00020126360014br.gov.bcb.pix0114PREVIA-VISUAL52040000530398654045990" +
  "5802BR5915PREVIA EXEMPLO6009CURITIBA62070503***6304";
export const FIXTURE_PIX_COPY_PASTE = body + crc16(body);

export function fixturePix() {
  return {
    qrCodeBase64: FIXTURE_PIX_PNG_BASE64,
    copyPaste: FIXTURE_PIX_COPY_PASTE,
    expiresAt: new Date(Date.now() + 1000 * 60 * 60 * 24).toISOString(),
  };
}
