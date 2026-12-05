export default {
  semi: true,
  singleQuote: false,
  trailingComma: "all",
  printWidth: 100,
  // O .gitattributes normaliza o índice para LF; no Windows com core.autocrlf=true
  // o checkout vira CRLF e o format:check acusaria todos os .mjs/.css/.html.
  endOfLine: "auto",
};
