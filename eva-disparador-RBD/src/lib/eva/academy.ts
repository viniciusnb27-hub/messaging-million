import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";

const rpc = createRpcCaller("eva_academy_rpc_failed");

export type AcademySnapshot = {
  products?: Array<{ id: string; code: string; name: string }>;
  pendingContent?: Array<{
    id: string;
    entity_type: "COURSE" | "MODULE" | "LESSON";
    entity_id: string;
    version: number;
    status: "DRAFT";
    created_by: string;
    created_at: string;
    payload: Record<string, unknown>;
  }>;
  courses: Array<{
    id: string;
    course_key: string;
    title: string;
    product_id?: string | null;
    status?: "DRAFT" | "PUBLISHED" | "RETIRED";
    description?: string | null;
    pass_score_bps: number;
    grants_capability?: string | null;
  }>;
  modules: Array<{
    id: string;
    course_id: string;
    module_key: string;
    title: string;
    description?: string | null;
    sequence: number;
    status?: "DRAFT" | "PUBLISHED" | "RETIRED";
  }>;
  lessons: Array<{
    id: string;
    module_id: string;
    lesson_key: string;
    title: string;
    lesson_type: "CONTENT" | "QUIZ" | "SIMULATION" | "CHECKPOINT";
    content_text: string | null;
    sequence: number;
    required: boolean;
  }>;
  enrollments: Array<{
    id: string;
    course_id: string;
    user_id: string;
    user_name?: string | null;
    status: string;
    progress_bps: number;
    best_score_bps?: number | null;
    completed_at?: string | null;
  }>;
  progress: Array<{
    id: string;
    enrollment_id: string;
    lesson_id: string;
    status: string;
    score_bps?: number | null;
    attempts: number;
    completed_at?: string | null;
  }>;
  certifications: Array<{
    id: string;
    course_id: string;
    user_id: string;
    certification_key: string;
    status: string;
    score_bps: number;
    grants_capability?: string | null;
    issued_at: string;
  }>;
  externalEffects: false;
};

export function useEvaAcademy(
  empresaId?: string | null,
  userId?: string | null,
  capabilities: string[] = [],
) {
  const queryClient = useQueryClient();
  const queryKey = ["eva-academy", userId, empresaId, capabilities] as const;
  const invalidate = () => queryClient.invalidateQueries({ queryKey });
  const query = useQuery({
    queryKey,
    enabled: Boolean(empresaId && userId),
    queryFn: () => rpc<AcademySnapshot>("eva_academy_snapshot", { p_empresa_id: empresaId }),
  });
  const enroll = useMutation({
    mutationFn: (input: { courseId: string; idempotencyKey: string }) =>
      rpc<Record<string, unknown>>("eva_academy_enroll", {
        p_course_id: input.courseId,
        p_user_id: userId,
        p_idempotency_key: input.idempotencyKey,
      }),
    onSuccess: invalidate,
  });
  const completeLesson = useMutation({
    mutationFn: (input: { enrollmentId: string; lessonId: string; idempotencyKey: string }) =>
      rpc<Record<string, unknown>>("eva_academy_complete_lesson", {
        p_enrollment_id: input.enrollmentId,
        p_lesson_id: input.lessonId,
        p_evidence: { source: "EVA_ACADEMY_UI" },
        p_score_bps: null,
        p_idempotency_key: input.idempotencyKey,
      }),
    onSuccess: invalidate,
  });
  const certify = useMutation({
    mutationFn: (input: { enrollmentId: string; idempotencyKey: string }) =>
      rpc<Record<string, unknown>>("eva_academy_issue_certification", {
        p_enrollment_id: input.enrollmentId,
        p_idempotency_key: input.idempotencyKey,
      }),
    onSuccess: invalidate,
  });
  const proposeCourse = useMutation({
    mutationFn: (input: {
      empresaId: string;
      courseId?: string | null;
      courseKey: string;
      title: string;
      description: string | null;
      productId: string | null;
      businessUnitId: string | null;
      passScoreBps: number;
      grantsCapability: string | null;
      idempotencyKey: string;
    }) =>
      rpc<Record<string, unknown>>("eva_academy_course_propose", {
        p_empresa_id: input.empresaId,
        p_course_id: input.courseId ?? null,
        p_course_key: input.courseKey,
        p_title: input.title,
        p_description: input.description,
        p_product_id: input.productId,
        p_business_unit_id: input.businessUnitId,
        p_pass_score_bps: input.passScoreBps,
        p_grants_capability: input.grantsCapability,
        p_idempotency_key: input.idempotencyKey,
      }),
    onSuccess: invalidate,
  });
  const proposeLesson = useMutation({
    mutationFn: (input: {
      lessonId?: string | null;
      moduleId: string;
      lessonKey: string;
      title: string;
      lessonType: "CONTENT" | "QUIZ" | "SIMULATION" | "CHECKPOINT";
      content: Record<string, unknown>;
      sequence: number;
      required: boolean;
      idempotencyKey: string;
    }) =>
      rpc<Record<string, unknown>>("eva_academy_lesson_propose", {
        p_lesson_id: input.lessonId ?? null,
        p_module_id: input.moduleId,
        p_lesson_key: input.lessonKey,
        p_title: input.title,
        p_lesson_type: input.lessonType,
        p_content: input.content,
        p_sequence: input.sequence,
        p_required: input.required,
        p_idempotency_key: input.idempotencyKey,
      }),
    onSuccess: invalidate,
  });
  const proposeModule = useMutation({
    mutationFn: (input: {
      moduleId?: string | null;
      courseId: string;
      moduleKey: string;
      title: string;
      description: string | null;
      sequence: number;
      idempotencyKey: string;
    }) =>
      rpc<Record<string, unknown>>("eva_academy_module_propose", {
        p_module_id: input.moduleId ?? null,
        p_course_id: input.courseId,
        p_module_key: input.moduleKey,
        p_title: input.title,
        p_description: input.description,
        p_sequence: input.sequence,
        p_idempotency_key: input.idempotencyKey,
      }),
    onSuccess: invalidate,
  });
  const reviewContent = useMutation({
    mutationFn: ({
      revisionId,
      decision,
      reason,
      idempotencyKey,
    }: {
      revisionId: string;
      decision: "PUBLISH" | "REJECT";
      reason: string;
      idempotencyKey: string;
    }) =>
      rpc<Record<string, unknown>>("eva_academy_content_review", {
        p_revision_id: revisionId,
        p_decision: decision,
        p_reason: reason,
        p_idempotency_key: idempotencyKey,
      }),
    onSuccess: invalidate,
  });
  return {
    query,
    enroll,
    completeLesson,
    certify,
    proposeCourse,
    proposeModule,
    proposeLesson,
    reviewContent,
  };
}
