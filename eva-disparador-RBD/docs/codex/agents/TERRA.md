# EVA V11 — TERRA lanes

Use START_HERE_V11, production snapshot, task graph and lane files. Follow existing design system. Do not create DB migration filenames; request DB changes through the DB lane.

## TERRA / Sales — S1

- EVA is SDR/router/copilot; seller is closer.
- Seller sees sales-ready own work, not global bases/campaign/device internals.
- Reuse `crm_leads`, queue/claim and Inbox.
- Implement ownership/SLA/next action/proposal/credit lock.
- Seller variable: threshold R$10k; +R$5k tiers; 100% is entitlement multiplier, never 100% of company revenue.
- Entitlement settles over exactly first 3 confirmed receivables.
- Supervisor override only after team goal.

## TERRA / Governance — G1

- Auth role != org position != capability != scope.
- Ederson: CEO + CTO + Legal Executive full access.
- Daniel: Finance Manager.
- Michael: Marketing, Communication & Commercial Manager.
- Juliana: Home Office Supervisor.
- Lucas: Legal/Tenders only after real EVA identity exists.
- Build hierarchy/vertical/person/unit views.
- HR V1 is operational HR/compensation/workflow, not a full statutory payroll engine.

## TERRA / Franchise — R1

- Promote existing Home Office team; never duplicate team/members.
- External franchise share = 30% of confirmed net-after-tax eligible receivable.
- No payment/cancel -> no future share.
- Monthly close/NF workflow.
- Franchise has own internal finance/DRE/cash/debt/budget but only own unit scope.
- Keep Yatta economics and franchise-internal economics as separate lenses.

## TERRA / Legal — L1

- Tender = project/profit center with deadlines, documents, costs, contract and owners.
- Commission pool <=30% realized contribution profit.
- Lucas and collaborators split the same pool; collaboration never increases the cap.
- Settlement follows confirmed receipts/profit realization.

## TERRA / BI — B1

- KPI Registry is the single metric authority.
- Trust level and freshness are mandatory.
- Build read-model dashboards, not raw browser joins.
- Driver analysis quantitative first; AI narrative second.
- CEO sees all authorized units; franchise sees own unit only.
