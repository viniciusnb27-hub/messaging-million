import { useState } from "react";
import { GraduationCap, ShieldCheck } from "lucide-react";
import { GlassCard, StatusBadge, SurfaceHint } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { YattaAcademyPanel } from "@/components/eva/YattaAcademyPanel";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaAcademy } from "@/lib/eva/academy";
import { hasEvaV11Capability } from "@/lib/eva/v11/runtime";
import { describeError } from "@/lib/eva/conversation-errors";

/** Scoped Academy administration, content authorship, and progress read model. */
export default function AcademyAdminV11Page({ embedded = false }: { embedded?: boolean }) {
  const runtime = useEvaV11Runtime();
  const canManage = hasEvaV11Capability(runtime.data, "academy.content.publish");
  const academy = useEvaAcademy(
    runtime.data?.empresaId,
    runtime.data?.userId,
    runtime.data?.capabilities ?? [],
  );
  const data = academy.query.data;
  const courses = new Map((data?.courses ?? []).map((course) => [course.id, course.title]));
  const certifications = new Map(
    (data?.certifications ?? []).map((item) => [`${item.user_id}:${item.course_id}`, item]),
  );
  const canPropose = hasEvaV11Capability(runtime.data, "academy.content.propose");
  const canPublish = hasEvaV11Capability(runtime.data, "academy.content.publish");
  const [courseKey, setCourseKey] = useState("");
  const [courseTitle, setCourseTitle] = useState("");
  const [courseDescription, setCourseDescription] = useState("");
  const [businessUnitId, setBusinessUnitId] = useState(runtime.data?.primaryBusinessUnitId ?? "");
  const [productId, setProductId] = useState("");
  const [moduleKey, setModuleKey] = useState("");
  const [moduleTitle, setModuleTitle] = useState("");
  const [lessonModuleId, setLessonModuleId] = useState("");
  const [lessonKey, setLessonKey] = useState("");
  const [lessonTitle, setLessonTitle] = useState("");
  const [lessonText, setLessonText] = useState("");
  const [reviewReason, setReviewReason] = useState("");
  const [idempotencyKeys, setIdempotencyKeys] = useState<Record<string, string>>(() => ({
    course: crypto.randomUUID(),
    module: crypto.randomUUID(),
    lesson: crypto.randomUUID(),
  }));

  if (!canManage) {
    return (
      <SurfaceHint
        title="Gestão Academy indisponível"
        description="Seu acesso não permite publicar nem administrar cursos. Peça a liberação ao responsável pela EVA."
      />
    );
  }

  return (
    <div className="space-y-6 pb-10">
      {embedded ? null : (
        <div className="flex items-center gap-3">
          <GraduationCap className="size-6 text-primary" />
          <div>
            <h1 className="text-2xl font-semibold tracking-tight">Gestão Academy</h1>
            <p className="text-sm text-muted-foreground">
              Cursos, publicação, matrículas e progresso da equipe.
            </p>
          </div>
        </div>
      )}
      <YattaAcademyPanel
        empresaId={runtime.data?.empresaId}
        mode="team"
        viewerUserId={runtime.data?.userId ?? null}
      />
      <SurfaceHint
        icon={ShieldCheck}
        title="Como funciona"
        description="Crie o curso como rascunho, depois os módulos e as aulas. A diretoria aprova a publicação com um motivo, e fica registrado quem publicou. Provas e gabaritos ainda não estão liberados."
      />
      {canPropose || canPublish ? (
        <GlassCard className="space-y-4 p-5">
          <h2 className="font-semibold">Criar ou propor conteúdo</h2>
          <div className="grid gap-3 md:grid-cols-2">
            <Input
              aria-label="Chave do curso"
              value={courseKey}
              onChange={(event) => setCourseKey(event.target.value)}
              placeholder="Código curto do curso (ex.: telemedicina-basico)"
            />
            <Input
              aria-label="Título do curso"
              value={courseTitle}
              onChange={(event) => setCourseTitle(event.target.value)}
              placeholder="Título"
            />
            <select
              aria-label="Escopo de produto"
              value={productId}
              onChange={(event) => setProductId(event.target.value)}
              className="h-10 rounded-md border border-input bg-background px-3 text-sm"
            >
              <option value="">Curso geral da empresa</option>
              {(data?.products ?? []).map((product) => (
                <option key={product.id} value={product.id}>
                  {product.name}
                </option>
              ))}
            </select>
            <Input
              aria-label="ID da unidade (opcional para curso global)"
              value={businessUnitId}
              onChange={(event) => setBusinessUnitId(event.target.value)}
              placeholder="Deixe vazio para valer para toda a empresa"
            />
            <Textarea
              aria-label="Descrição do curso"
              value={courseDescription}
              onChange={(event) => setCourseDescription(event.target.value)}
              placeholder="Descrição fornecida pelo autor"
            />
          </div>
          <Button
            disabled={
              academy.proposeCourse.isPending ||
              !courseKey.trim() ||
              !courseTitle.trim() ||
              !runtime.data?.empresaId
            }
            onClick={() =>
              academy.proposeCourse.mutate(
                {
                  empresaId: runtime.data!.empresaId!,
                  courseKey: courseKey.trim(),
                  title: courseTitle.trim(),
                  description: courseDescription || null,
                  productId: productId || null,
                  businessUnitId: businessUnitId.trim() || null,
                  passScoreBps: 7000,
                  grantsCapability: null,
                  idempotencyKey: idempotencyKeys.course,
                },
                {
                  onSuccess: () =>
                    setIdempotencyKeys((current) => ({ ...current, course: crypto.randomUUID() })),
                },
              )
            }
          >
            Salvar curso como rascunho
          </Button>
          {(data?.courses ?? [])
            .filter((course) => course.status === "PUBLISHED")
            .map((course) => (
              <section
                key={`module-${course.id}`}
                className="space-y-3 rounded-xl border border-border/70 p-4"
              >
                <h3 className="font-medium">Propor módulo para {course.title}</h3>
                <div className="grid gap-3 md:grid-cols-2">
                  <Input
                    aria-label={`Chave do módulo de ${course.title}`}
                    value={moduleKey}
                    onChange={(event) => setModuleKey(event.target.value)}
                    placeholder="Chave do módulo"
                  />
                  <Input
                    aria-label={`Título do módulo de ${course.title}`}
                    value={moduleTitle}
                    onChange={(event) => setModuleTitle(event.target.value)}
                    placeholder="Título do módulo"
                  />
                </div>
                <Button
                  disabled={
                    !moduleKey.trim() || !moduleTitle.trim() || academy.proposeModule.isPending
                  }
                  onClick={() =>
                    academy.proposeModule.mutate(
                      {
                        courseId: course.id,
                        moduleKey: moduleKey.trim(),
                        title: moduleTitle.trim(),
                        description: null,
                        sequence: 1,
                        idempotencyKey: idempotencyKeys.module,
                      },
                      {
                        onSuccess: () =>
                          setIdempotencyKeys((current) => ({
                            ...current,
                            module: crypto.randomUUID(),
                          })),
                      },
                    )
                  }
                >
                  Salvar módulo como rascunho
                </Button>
              </section>
            ))}
          {(data?.courses ?? [])
            .filter((course) => course.status === "DRAFT")
            .map((course) => (
              <section key={course.id} className="space-y-3 rounded-xl border border-border/70 p-4">
                <h3 className="font-medium">
                  Curso {course.title} ainda precisa ser publicado pela diretoria antes de criar
                  módulos.
                </h3>
              </section>
            ))}
          {(data?.modules ?? [])
            .filter((module) => module.status === "PUBLISHED")
            .map((module) => (
              <section key={module.id} className="space-y-3 rounded-xl border border-border/70 p-4">
                <h3 className="font-medium">Propor aula para o módulo {module.title}</h3>
                <div className="grid gap-3 md:grid-cols-2">
                  <Input
                    aria-label={`Módulo de ${module.title}`}
                    value={lessonModuleId || module.id}
                    onChange={(event) => setLessonModuleId(event.target.value)}
                    placeholder="ID do módulo"
                  />
                  <Input
                    aria-label={`Chave da aula de ${module.title}`}
                    value={lessonKey}
                    onChange={(event) => setLessonKey(event.target.value)}
                    placeholder="Chave da aula"
                  />
                  <Input
                    aria-label={`Título da aula de ${module.title}`}
                    value={lessonTitle}
                    onChange={(event) => setLessonTitle(event.target.value)}
                    placeholder="Título da aula"
                  />
                  <Textarea
                    aria-label={`Texto da aula de ${module.title}`}
                    value={lessonText}
                    onChange={(event) => setLessonText(event.target.value)}
                    placeholder="Texto fornecido pelo autor"
                  />
                </div>
                <Button
                  disabled={
                    !lessonKey.trim() ||
                    !lessonTitle.trim() ||
                    !lessonText.trim() ||
                    academy.proposeLesson.isPending
                  }
                  onClick={() =>
                    academy.proposeLesson.mutate(
                      {
                        moduleId: lessonModuleId.trim() || module.id,
                        lessonKey: lessonKey.trim(),
                        title: lessonTitle.trim(),
                        lessonType: "CONTENT",
                        content: { text: lessonText },
                        sequence: 1,
                        required: true,
                        idempotencyKey: idempotencyKeys.lesson,
                      },
                      {
                        onSuccess: () =>
                          setIdempotencyKeys((current) => ({
                            ...current,
                            lesson: crypto.randomUUID(),
                          })),
                      },
                    )
                  }
                >
                  Salvar aula como rascunho
                </Button>
              </section>
            ))}
        </GlassCard>
      ) : null}
      {canPublish ? (
        <GlassCard className="space-y-3 p-5">
          <h2 className="font-semibold">Rascunhos para publicação</h2>
          {(data?.pendingContent ?? []).map((revision) => (
            <div
              key={revision.id}
              className="flex flex-wrap items-center justify-between gap-3 rounded-xl border border-border/70 p-3"
            >
              <span>
                {revision.entity_type} · versão {revision.version} · autor {revision.created_by}
              </span>
              <details className="basis-full text-sm">
                <summary className="cursor-pointer text-muted-foreground">
                  Ver conteúdo da revisão
                </summary>
                <pre className="mt-2 max-h-64 overflow-auto whitespace-pre-wrap rounded-md bg-muted/40 p-3 text-xs">
                  {JSON.stringify(revision.payload, null, 2)}
                </pre>
              </details>
              <div className="flex gap-2">
                <Input
                  aria-label={`Motivo da decisão ${revision.id}`}
                  value={reviewReason}
                  onChange={(event) => setReviewReason(event.target.value)}
                  placeholder="Motivo da decisão"
                />
                <Button
                  disabled={!reviewReason.trim() || academy.reviewContent.isPending}
                  onClick={() => {
                    const action = `review:publish:${revision.id}`;
                    const idempotencyKey = idempotencyKeys[action] ?? crypto.randomUUID();
                    setIdempotencyKeys((current) => ({ ...current, [action]: idempotencyKey }));
                    academy.reviewContent.mutate(
                      {
                        revisionId: revision.id,
                        decision: "PUBLISH",
                        reason: reviewReason.trim(),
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
                >
                  Publicar
                </Button>
                <Button
                  variant="outline"
                  disabled={!reviewReason.trim() || academy.reviewContent.isPending}
                  onClick={() => {
                    const action = `review:reject:${revision.id}`;
                    const idempotencyKey = idempotencyKeys[action] ?? crypto.randomUUID();
                    setIdempotencyKeys((current) => ({ ...current, [action]: idempotencyKey }));
                    academy.reviewContent.mutate(
                      {
                        revisionId: revision.id,
                        decision: "REJECT",
                        reason: reviewReason.trim(),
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
                >
                  Rejeitar
                </Button>
              </div>
            </div>
          ))}
          {!(data?.pendingContent ?? []).length ? (
            <p className="text-sm text-muted-foreground">Nenhum rascunho.</p>
          ) : null}
        </GlassCard>
      ) : null}
      {academy.reviewContent.error ? (
        <p role="alert" className="text-sm text-destructive">
          Não foi possível revisar. A decisão precisa ser feita por outra pessoa da diretoria,
          diferente de quem criou a versão. {describeError(academy.reviewContent.error, "")}
        </p>
      ) : null}
      {academy.query.error ? (
        <SurfaceHint
          title="Academy indisponível"
          description={describeError(
            academy.query.error,
            "Tente novamente. Se o problema persistir, informe o gestor da operação.",
          )}
        />
      ) : null}
      <div className="space-y-3">
        {(data?.enrollments ?? []).map((enrollment) => {
          const certification = certifications.get(`${enrollment.user_id}:${enrollment.course_id}`);
          return (
            <GlassCard key={enrollment.id} className="p-4">
              <div className="grid gap-3 md:grid-cols-5">
                <div>
                  <p className="text-xs text-muted-foreground">Matrícula</p>
                  <p className="font-mono text-xs">{enrollment.id}</p>
                </div>
                <div>
                  <p className="text-xs text-muted-foreground">Curso</p>
                  <p className="font-medium">
                    {courses.get(enrollment.course_id) ?? enrollment.course_id}
                  </p>
                </div>
                <div>
                  <p className="text-xs text-muted-foreground">Aluno</p>
                  <p className="font-mono text-xs">{enrollment.user_id}</p>
                </div>
                <div>
                  <p className="text-xs text-muted-foreground">Status / progresso</p>
                  <p>
                    <StatusBadge tone="info">{enrollment.status}</StatusBadge>{" "}
                    <span className="text-sm">{(enrollment.progress_bps / 100).toFixed(1)}%</span>
                  </p>
                </div>
                <div>
                  <p className="text-xs text-muted-foreground">Certificação</p>
                  <p className="text-sm">
                    {certification
                      ? `${certification.status} · ${certification.certification_key}`
                      : "Não emitida"}
                  </p>
                </div>
              </div>
            </GlassCard>
          );
        })}
      </div>
    </div>
  );
}
