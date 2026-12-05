import { useMemo, useState } from "react";
import type { AppRole } from "@/hooks/useUserRole";
import { getDefaultEvaWorkContext, getStoredEvaWorkContext } from "@/lib/eva/role-surface-registry";
import { useAuthStore } from "@/stores/authStore";
import { Award, BookOpen, CheckCircle2, GraduationCap, ShieldCheck } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, StatusBadge, SurfaceHint } from "@/components/eva";
import { YattaAcademyEntryCard, YattaAcademyPanel } from "@/components/eva/YattaAcademyPanel";
import { ACADEMY_MODULO_FLAG } from "@/lib/eva/yatta-academy";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaAcademy } from "@/lib/eva/academy";
import { hasEvaV11Capability, hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { describeError } from "@/lib/eva/conversation-errors";

export default function AcademyNativeV11Page() {
  const [idempotencyKeys, setIdempotencyKeys] = useState<Record<string, string>>({});
  const runtime = useEvaV11Runtime();
  const academy = useEvaAcademy(
    runtime.data?.empresaId,
    runtime.data?.userId,
    runtime.data?.capabilities ?? [],
  );
  const data = academy.query.data;
  const canManage = hasEvaV11Capability(runtime.data, "org.manage");
  const canReadScopedProgress = [
    "academy.team.read",
    "academy.franchise.read",
    "academy.company.read",
  ].some((capability) => hasEvaV11Capability(runtime.data, capability));
  const ownEnrollments = useMemo(
    () => (data?.enrollments ?? []).filter((item) => item.user_id === runtime.data?.userId),
    [data?.enrollments, runtime.data?.userId],
  );
  const ownCourseIds = useMemo(
    () => new Set(ownEnrollments.map((item) => item.course_id)),
    [ownEnrollments],
  );
  const ownCertifications = useMemo(
    () => (data?.certifications ?? []).filter((item) => item.user_id === runtime.data?.userId),
    [data?.certifications, runtime.data?.userId],
  );

  const enrollmentByCourse = useMemo(
    () => new Map(ownEnrollments.map((item) => [item.course_id, item])),
    [ownEnrollments],
  );
  const certificationByCourse = useMemo(
    () =>
      new Map(
        ownCertifications
          .filter((item) => item.status === "ACTIVE")
          .map((item) => [item.course_id, item]),
      ),
    [ownCertifications],
  );
  const revokedCertificationByCourse = useMemo(
    () =>
      new Map(
        ownCertifications
          .filter((item) => item.status === "REVOKED")
          .map((item) => [item.course_id, item]),
      ),
    [ownCertifications],
  );
  const progressByLesson = useMemo(
    () =>
      new Map(
        (data?.progress ?? []).map((item) => [`${item.enrollment_id}:${item.lesson_id}`, item]),
      ),
    [data?.progress],
  );

  // Papel ativo vendedor ("Atuar como"): só a própria linha do Academy.
  const runtimeRoles = (runtime.data?.roles ?? []) as AppRole[];
  const viewerIsSeller =
    runtime.data?.ownerCLevel !== true &&
    !runtimeRoles.includes("c_level") &&
    getDefaultEvaWorkContext(
      runtimeRoles,
      runtimeRoles.includes("supervisor")
        ? "supervisor"
        : runtimeRoles.includes("seller")
          ? "seller"
          : null,
      getStoredEvaWorkContext(runtime.data?.userId),
    ) === "seller";
  const profileUser = useAuthStore((state) => state.user);
  const viewerName =
    (profileUser?.user_metadata as { name?: string } | undefined)?.name ??
    profileUser?.email?.split("@")[0] ??
    null;

  // Flag ligada: o Academy roda como módulo separado; os cursos nativos somem.
  if (hasEvaV11Flag(runtime.data, ACADEMY_MODULO_FLAG)) {
    return (
      <div className="space-y-6 pb-10">
        <div>
          <div className="flex items-center gap-2">
            <GraduationCap className="size-6 text-primary" />
            <h1 className="text-2xl font-semibold tracking-tight">Academy EVA</h1>
          </div>
          <p className="mt-1 max-w-3xl text-sm text-muted-foreground">
            O Academy é um módulo da EVA: você entra com o mesmo login e acompanha o progresso aqui.
          </p>
        </div>
        <YattaAcademyEntryCard
          empresaId={runtime.data?.empresaId}
          viewerIsSeller={viewerIsSeller}
        />
        <YattaAcademyPanel
          empresaId={runtime.data?.empresaId}
          mode={canReadScopedProgress ? "team" : "self"}
          viewerUserId={runtime.data?.userId ?? null}
          viewerIsSeller={viewerIsSeller}
          viewerName={viewerName}
        />
      </div>
    );
  }

  return (
    <div className="space-y-6 pb-10">
      <div>
        <div className="flex items-center gap-2">
          <GraduationCap className="size-6 text-primary" />
          <h1 className="text-2xl font-semibold tracking-tight">Academy EVA</h1>
        </div>
        <p className="mt-1 max-w-3xl text-sm text-muted-foreground">
          Cursos, aulas, progresso e certificações da sua empresa, com o mesmo acesso que você já
          usa na EVA.
        </p>
      </div>

      {/* Sem curso publicado só aparece o vazio: o progresso "0/9 módulos" contradiria a mensagem. */}
      {(data?.courses ?? []).length ? (
        <>
          <YattaAcademyPanel
            empresaId={runtime.data?.empresaId}
            mode="self"
            viewerUserId={runtime.data?.userId ?? null}
            viewerIsSeller={viewerIsSeller}
            viewerName={viewerName}
          />

          <SurfaceHint
            icon={ShieldCheck}
            title="Sem outro login"
            description="Você conclui os cursos aqui mesmo na EVA. Quando uma certificação libera uma nova permissão, quem emite é um gestor autorizado, nunca o próprio aluno."
          />
        </>
      ) : null}

      {academy.query.error ? (
        <SurfaceHint
          title={getAcademyLoadError(academy.query.error).title}
          description={getAcademyLoadError(academy.query.error).description}
        />
      ) : null}

      {[
        ["enroll", academy.enroll.error, "Não foi possível iniciar o curso."],
        ["completeLesson", academy.completeLesson.error, "Não foi possível concluir a aula."],
        ["certify", academy.certify.error, "Não foi possível emitir a certificação."],
      ].map(([action, error, message]) =>
        error ? (
          <p key={String(action)} role="alert" className="text-sm text-destructive">
            {String(message)} Tente novamente. Se o problema persistir, contate o gestor.
          </p>
        ) : null,
      )}

      {academy.query.isLoading ? (
        <p role="status" className="text-sm text-muted-foreground">
          Carregando seus cursos...
        </p>
      ) : null}

      {!academy.query.isLoading && !academy.query.error && !(data?.courses ?? []).length ? (
        <SurfaceHint
          title="Nenhum curso publicado para esta operação"
          description="O acesso ao Academy está ativo. Assim que a empresa publicar um curso, ele aparecerá nesta aba sem exigir outro login."
        />
      ) : null}

      <div className="space-y-5">
        {(data?.courses ?? []).map((course) => {
          const enrollment = enrollmentByCourse.get(course.id);
          const certification = certificationByCourse.get(course.id);
          const revokedCertification = revokedCertificationByCourse.get(course.id);
          const grantsPrivilege = Boolean(course.grants_capability);
          const isOwnEnrollment = enrollment?.user_id === runtime.data?.userId;
          const canIssue =
            enrollment?.status === "PASSED" &&
            !certification &&
            !revokedCertification &&
            (!grantsPrivilege || (canManage && !isOwnEnrollment));
          const modules = (data?.modules ?? []).filter((module) => module.course_id === course.id);

          return (
            <GlassCard key={course.id} className="overflow-hidden p-0">
              <div className="p-5">
                <div className="flex items-start justify-between gap-4">
                  <div className="flex gap-3">
                    <BookOpen className="mt-1 size-5 text-primary" />
                    <div>
                      <p className="font-semibold">{course.title}</p>
                      <p className="mt-1 text-sm text-muted-foreground">
                        {course.description || "Curso oficial da Academy EVA."}
                      </p>
                    </div>
                  </div>
                  <StatusBadge
                    tone={
                      certification
                        ? "success"
                        : revokedCertification
                          ? "warning"
                          : enrollment
                            ? "info"
                            : "warning"
                    }
                  >
                    {certification
                      ? "CERTIFICADO"
                      : revokedCertification
                        ? "CERTIFICAÇÃO REVOGADA"
                        : (enrollment?.status ?? "DISPONÍVEL")}
                  </StatusBadge>
                </div>

                <div className="mt-4 grid gap-3 sm:grid-cols-3">
                  <div className="rounded-xl border border-border/70 p-3">
                    <p className="text-xs text-muted-foreground">Progresso</p>
                    <p className="mt-1 font-semibold">
                      {((enrollment?.progress_bps ?? 0) / 100).toFixed(0)}%
                    </p>
                  </div>
                  <div className="rounded-xl border border-border/70 p-3">
                    <p className="text-xs text-muted-foreground">Melhor score</p>
                    <p className="mt-1 font-semibold">
                      {enrollment?.best_score_bps == null
                        ? "N/D"
                        : `${(enrollment.best_score_bps / 100).toFixed(1)}%`}
                    </p>
                  </div>
                  <div className="rounded-xl border border-border/70 p-3">
                    <p className="text-xs text-muted-foreground">Capability</p>
                    <p className="mt-1 truncate text-sm font-semibold">
                      {course.grants_capability || "—"}
                    </p>
                  </div>
                </div>

                {!enrollment ? (
                  <div className="mt-4 flex justify-end">
                    <Button
                      onClick={() =>
                        (() => {
                          const action = `enroll:${course.id}`;
                          const idempotencyKey = idempotencyKeys[action] ?? crypto.randomUUID();
                          setIdempotencyKeys((current) => ({
                            ...current,
                            [action]: idempotencyKey,
                          }));
                          academy.enroll.mutate(
                            { courseId: course.id, idempotencyKey },
                            {
                              onSuccess: () =>
                                setIdempotencyKeys((current) => {
                                  const next = { ...current };
                                  delete next[action];
                                  return next;
                                }),
                            },
                          );
                        })()
                      }
                      disabled={academy.enroll.isPending}
                    >
                      {academy.enroll.isPending ? "Iniciando curso…" : "Iniciar curso"}
                    </Button>
                  </div>
                ) : null}
              </div>

              {enrollment ? (
                <div className="border-t border-border/70 bg-muted/15 px-5 py-4">
                  <div className="space-y-4">
                    {modules.map((module) => {
                      const lessons = (data?.lessons ?? []).filter(
                        (lesson) => lesson.module_id === module.id,
                      );
                      return (
                        <section
                          key={module.id}
                          className="rounded-2xl border border-border/70 bg-background/60 p-4"
                        >
                          <div className="mb-3">
                            <p className="font-medium">{module.title}</p>
                            {module.description ? (
                              <p className="mt-1 text-xs text-muted-foreground">
                                {module.description}
                              </p>
                            ) : null}
                          </div>
                          <div className="space-y-2">
                            {lessons.map((lesson) => {
                              const progress = progressByLesson.get(
                                `${enrollment.id}:${lesson.id}`,
                              );
                              const completed = progress?.status === "COMPLETED";
                              const isContent = lesson.lesson_type === "CONTENT";
                              const contentText =
                                typeof lesson.content_text === "string"
                                  ? lesson.content_text.trim()
                                  : "";
                              return (
                                <div
                                  key={lesson.id}
                                  className="flex flex-col gap-3 rounded-xl border border-border/60 p-3 sm:flex-row sm:items-center sm:justify-between"
                                >
                                  <div className="min-w-0">
                                    <div className="flex items-center gap-2">
                                      <p className="text-sm font-medium">{lesson.title}</p>
                                      <StatusBadge tone={completed ? "success" : "info"}>
                                        {lesson.lesson_type}
                                      </StatusBadge>
                                    </div>
                                    <p className="mt-1 text-xs text-muted-foreground">
                                      {lesson.required ? "Obrigatória" : "Opcional"}
                                      {progress?.attempts
                                        ? ` · ${progress.attempts} tentativa(s)`
                                        : ""}
                                      {progress?.score_bps != null
                                        ? ` · score ${(progress.score_bps / 100).toFixed(1)}%`
                                        : ""}
                                    </p>
                                    {contentText ? (
                                      <p className="mt-3 whitespace-pre-wrap break-words text-sm">
                                        {contentText}
                                      </p>
                                    ) : (
                                      <p className="mt-3 text-sm text-muted-foreground">
                                        Conteúdo ainda não disponibilizado.
                                      </p>
                                    )}
                                  </div>
                                  {completed ? (
                                    <div className="flex items-center gap-2 text-sm text-success">
                                      <CheckCircle2 className="size-4" /> Concluída
                                    </div>
                                  ) : !isContent ? (
                                    <p className="text-sm text-muted-foreground">
                                      Avaliação ainda não disponibilizada. A nota segue a avaliação
                                      oficial do curso, sem autodeclaração.
                                    </p>
                                  ) : (
                                    <div className="flex items-center gap-2">
                                      <Button
                                        size="sm"
                                        onClick={() => {
                                          const action = `lesson:${enrollment.id}:${lesson.id}`;
                                          const idempotencyKey =
                                            idempotencyKeys[action] ?? crypto.randomUUID();
                                          setIdempotencyKeys((current) => ({
                                            ...current,
                                            [action]: idempotencyKey,
                                          }));
                                          academy.completeLesson.mutate(
                                            {
                                              enrollmentId: enrollment.id,
                                              lessonId: lesson.id,
                                              idempotencyKey,
                                            },
                                            {
                                              onSuccess: () =>
                                                setIdempotencyKeys((current) => {
                                                  const next = { ...current };
                                                  delete next[action];
                                                  return next;
                                                }),
                                            },
                                          );
                                        }}
                                        disabled={academy.completeLesson.isPending || !contentText}
                                      >
                                        {academy.completeLesson.isPending
                                          ? "Concluindo aula…"
                                          : "Concluir"}
                                      </Button>
                                    </div>
                                  )}
                                </div>
                              );
                            })}
                          </div>
                        </section>
                      );
                    })}
                    {!modules.length ? (
                      <p className="text-sm text-muted-foreground">
                        Este curso ainda não possui módulos publicados.
                      </p>
                    ) : null}
                  </div>
                </div>
              ) : null}

              {enrollment?.status === "PASSED" ? (
                <div className="flex flex-wrap items-center justify-end gap-2 border-t border-border/70 px-5 py-4">
                  {canIssue ? (
                    <Button
                      onClick={() => {
                        const action = `certify:${enrollment.id}`;
                        const idempotencyKey = idempotencyKeys[action] ?? crypto.randomUUID();
                        setIdempotencyKeys((current) => ({ ...current, [action]: idempotencyKey }));
                        academy.certify.mutate(
                          { enrollmentId: enrollment.id, idempotencyKey },
                          {
                            onSuccess: () =>
                              setIdempotencyKeys((current) => {
                                const next = { ...current };
                                delete next[action];
                                return next;
                              }),
                          },
                        );
                      }}
                      disabled={academy.certify.isPending}
                    >
                      <Award className="mr-2 size-4" />
                      {academy.certify.isPending ? "Emitindo certificação…" : "Emitir certificação"}
                    </Button>
                  ) : null}
                  {!certification && !revokedCertification && grantsPrivilege && isOwnEnrollment ? (
                    <StatusBadge tone="warning">Aguardando gestor</StatusBadge>
                  ) : null}
                  {revokedCertification ? (
                    <StatusBadge tone="warning">Revisão do gestor necessária</StatusBadge>
                  ) : null}
                  {certification ? (
                    <StatusBadge tone="success">Certificação emitida</StatusBadge>
                  ) : null}
                </div>
              ) : null}
            </GlassCard>
          );
        })}
      </div>

      {canReadScopedProgress ? (
        <GlassCard className="p-5">
          <div className="flex items-center gap-2">
            <ShieldCheck className="size-5 text-primary" />
            <h2 className="font-semibold">Progresso da equipe no seu escopo</h2>
          </div>
          <p className="mt-1 text-sm text-muted-foreground">
            Matrículas e notas limitadas no servidor à equipe, franquia ou empresa autorizada.
          </p>
          <div className="mt-4 space-y-2">
            {(data?.enrollments ?? []).filter((item) => item.user_id !== runtime.data?.userId)
              .length ? (
              (data?.enrollments ?? [])
                .filter((item) => item.user_id !== runtime.data?.userId)
                .map((item) => {
                  const course = data?.courses.find((candidate) => candidate.id === item.course_id);
                  const grades = (data?.progress ?? []).filter(
                    (progress) => progress.enrollment_id === item.id,
                  );
                  return (
                    <div
                      key={item.id}
                      className="flex flex-wrap items-center justify-between gap-3 rounded-xl border border-border/70 p-3"
                    >
                      <div>
                        <p className="text-sm font-medium">{course?.title ?? "Curso"}</p>
                        <p className="text-xs text-muted-foreground">
                          {item.user_name || `Pessoa ${item.user_id}`} · {item.status}
                        </p>
                      </div>
                      <div className="text-right text-sm">
                        <p>{(item.progress_bps / 100).toFixed(0)}% concluído</p>
                        <p className="text-xs text-muted-foreground">
                          {grades.length
                            ? grades
                                .map((grade) =>
                                  grade.score_bps == null
                                    ? "Sem nota"
                                    : `${(grade.score_bps / 100).toFixed(1)}%`,
                                )
                                .join(" · ")
                            : "Sem avaliações"}
                        </p>
                      </div>
                    </div>
                  );
                })
            ) : (
              <p className="text-sm text-muted-foreground">
                Não há matrículas no escopo autorizado.
              </p>
            )}
          </div>
        </GlassCard>
      ) : null}

      <GlassCard className="p-5">
        <div className="flex items-center gap-2">
          <Award className="size-5 text-primary" />
          <h2 className="font-semibold">Certificações</h2>
        </div>
        <div className="mt-3 grid gap-3 md:grid-cols-2 xl:grid-cols-3">
          {(data?.certifications ?? []).length ? (
            data!.certifications.map((certification) => (
              <div key={certification.id} className="rounded-xl border border-border/70 p-4">
                <p className="text-sm font-medium">{certification.certification_key}</p>
                <p className="mt-1 text-xs text-muted-foreground">
                  Status: {certification.status === "ACTIVE" ? "Ativa" : certification.status}
                </p>
                <p className="mt-1 text-xs text-muted-foreground">
                  Score {(certification.score_bps / 100).toFixed(1)}%
                </p>
                <p className="mt-2 text-xs text-muted-foreground">
                  Capability: {certification.grants_capability || "nenhuma"}
                </p>
              </div>
            ))
          ) : (
            <p className="text-sm text-muted-foreground">Nenhuma certificação emitida ainda.</p>
          )}
        </div>
      </GlassCard>
    </div>
  );
}

export function getAcademyLoadError(error: unknown) {
  const message = error instanceof Error ? error.message : "";
  const normalized = message.toLocaleLowerCase("pt-BR");
  if (normalized.includes("academy access denied")) {
    return {
      title: "Academy indisponível para a operação selecionada",
      description:
        "Sua conta precisa estar vinculada à empresa ativa para carregar os cursos. Troque a operação ou solicite ao gestor a regularização do vínculo.",
    };
  }
  return {
    title: "Não foi possível carregar o Academy",
    description: describeError(
      error,
      "Tente novamente. Se o problema persistir, informe o gestor da operação.",
    ),
  };
}
