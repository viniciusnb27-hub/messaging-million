# Colocar o Messaging Million no GitHub

Esta pasta é a raiz do repositório: contém `pom.xml`, `src/`, `compose.yaml` e os arquivos de homologação. O ZIP já reúne todos os patches recuperados.

## 1. Extrair e conferir

Extraia o ZIP numa pasta nova. Não substitua sua instalação com banco e configurações em uso. Abra o PowerShell dentro da pasta `messaging-million` extraída.

```powershell
Test-Path .\pom.xml
git --version
```

O primeiro comando deve retornar `True`. Se Git não estiver instalado, instale-o antes de continuar. Não suba o arquivo ZIP como se fosse o código do repositório; versione o conteúdo extraído.

## 2. Criar o repositório vazio

No GitHub, crie um repositório chamado `messaging-million`, inicialmente privado. Não inicialize outro README, licença ou `.gitignore`: esta pasta já tem README e `.gitignore`. A licença de distribuição permanece uma decisão do proprietário.

Copie a URL HTTPS do novo repositório.

## 3. Primeiro commit

```powershell
git init -b main
git add .
git status --short
git diff --cached --stat
```

Os arquivos de ambiente versionados devem ser apenas `homologacao/.env.meta.example`, `.env.sqs.example` e `.env.rcs.example`, com os exemplos originais. Configurações preenchidas, backups, relatórios operacionais e JARs ficam fora do Git por meio do `.gitignore`.

Depois da conferência:

```powershell
git commit -m "Importa Messaging Million consolidado"
```

Se o Git solicitar identidade, configure `user.name` e `user.email` para este repositório com seus próprios dados e repita o commit. Não use um token como senha em um arquivo do projeto.

## 4. Enviar

Substitua a URL de exemplo pela URL copiada do seu repositório:

```powershell
git remote add origin https://github.com/SEU_USUARIO/messaging-million.git
git push -u origin main
```

Conclua a autenticação do GitHub solicitada pelo Git. Esses comandos pressupõem um repositório remoto vazio e uma pasta recém-extraída.

## 5. Rodar o ambiente local

Com Docker Desktop em execução:

```powershell
docker compose up --build
```

Em outro PowerShell, na mesma pasta:

```powershell
Invoke-RestMethod http://localhost:8080/actuator/health
powershell -NoProfile -ExecutionPolicy Bypass -File .\teste-carga-local.ps1 -Total 5000 -KeepAwake
```

O Compose raiz usa mock e fila local. `DELIVERED` nesse ambiente é simulado. O build Docker compila com os testes desabilitados; ele não substitui a suíte Maven.

## 6. Testes e próximos passos

Com JDK 21 e Maven 3.9+, em Linux/WSL e usuário não-root:

```bash
mvn -B --no-transfer-progress clean verify
```

O workflow incluído em `.github/workflows/ci.yml` executa a suíte Maven no GitHub Actions após push, pull request ou acionamento manual, se Actions estiver habilitado. Ele ainda não foi executado nesta distribuição. O teste longo de capacidade é opt-in e não roda automaticamente.

Referência: [GitHub — build e testes Java com Maven](https://docs.github.com/en/actions/tutorials/build-and-test-code/java-with-maven).

Depois, seguir `homologacao/README.md`: SQS + mock em ambiente separado, seguido de piloto Meta com destinatários autorizados. Os exemplos AWS usam `us-east-1`; ajuste para a região real da fila. No ambiente mostrado anteriormente pelo operador, a região era `us-east-2`. Nenhuma conta ou URL de fila foi gravada neste pacote.

O envio real ainda exige número/remetente, templates, credenciais, autorização dos destinatários e webhooks configurados. A conexão com a Eva é uma próxima etapa de desenvolvimento.
