// Source contracts are regression guards, NOT a PostgreSQL execution proof.
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const sql = readFileSync(
  "supabase/migrations/20260905012408_eva_academy_preproduction_content_contract.sql",
  "utf8",
);
const securitySql = readFileSync(
  "supabase/migrations/20260905014218_eva_academy_security_preproduction.sql",
  "utf8",
);
describe("Academy forward content migration contract", () => {
  it("projects only text while retaining all publication filters", () => {
    expect(sql).toContain(
      "'content_text',case when jsonb_typeof(l.content->'text')='string' then l.content->>'text' else null end",
    );
    expect(sql).toContain("c.status='PUBLISHED' and m.status='PUBLISHED' and l.status='PUBLISHED'");
    expect(sql).not.toContain("'content',l.content");
    expect(sql).toContain("private.eva_is_member(p_empresa_id,v_actor)");
  });

  it("rejects score input and unavailable assessments before writing progress", () => {
    const write = sql.indexOf("insert into public.eva_academy_lesson_progress");
    for (const guard of [
      "if p_score_bps is not null",
      "if v_lesson.lesson_type<>'CONTENT'",
      "Published lesson text unavailable",
      "Enrollment suspended",
    ])
      expect(sql.indexOf(guard)).toBeLessThan(write);
    expect(sql).toContain("c.empresa_id=v_enrollment.empresa_id");
    expect(sql).toContain("not private.eva_is_member(v_enrollment.empresa_id,v_actor)");
    expect(sql).toContain("where id=p_enrollment_id for update");
  });

  it("preserves the historical MAX threshold and scores while hardening lifecycle gates", () => {
    expect(sql).toContain("score_bps=public.eva_academy_lesson_progress.score_bps");
    expect(sql).toContain("v_recalc:=private.eva_academy_recalculate(p_enrollment_id)");
    expect(securitySql).toContain("max(coalesce(p.score_bps,0)) into v_completed,v_best");
    expect(securitySql).toContain("when v_enrollment.status='SUSPENDED' then 'SUSPENDED'");
    expect(securitySql).toContain("if v_enrollment.status='SUSPENDED'");
    expect(securitySql).toContain("Certification revoked");
    expect(securitySql).toContain("if v_course.status<>'PUBLISHED'");
    expect(securitySql).toContain("if not private.eva_is_member(v_enrollment.empresa_id,v_actor)");
    expect(securitySql).toContain("public.eva_academy_certifications.status<>'REVOKED'");
    expect(securitySql).toContain("public.eva_academy_certifications.revoked_at is null");
    expect(securitySql).toContain("if not found then\n    raise exception 'Certification revoked'");
    expect(securitySql).toContain("create or replace function private.eva_academy_recalculate");
    expect(securitySql).toContain(
      "create or replace function public.eva_academy_issue_certification",
    );
    expect(securitySql).not.toMatch(
      /update public\.eva_academy_courses|delete from|truncate|insert into public\.eva_academy_courses/i,
    );
  });

  it("requires published module and lesson rows for direct authenticated reads", () => {
    expect(securitySql).toContain(
      "alter table public.eva_academy_modules enable row level security",
    );
    expect(securitySql).toContain(
      "alter table public.eva_academy_lessons enable row level security",
    );
    expect(securitySql).toContain("status='PUBLISHED'\n  and exists(");
    expect(securitySql).toContain("and m.status='PUBLISHED'");
  });

  it("keeps anonymous execution revoked and does not add service or provider effects", () => {
    expect(sql).toContain(
      "revoke all on function public.eva_academy_snapshot(uuid) from public,anon",
    );
    expect(sql).toContain(
      "revoke all on function public.eva_academy_complete_lesson(uuid,uuid,integer,jsonb) from public,anon",
    );
    expect(sql).not.toMatch(/http_post|net\.http|externalEffects',true/);
  });
});
