export type ChatModelMode = "remote" | "shadow" | "local";
export type ChatProvider = "remote" | "local";

export type ChatRoutingGates = {
  localNodeHealthy?: boolean;
  localTenantAuthorized?: boolean;
  remoteProviderHealthy?: boolean;
};

export type ChatRoute = {
  primary: ChatProvider | null;
  shadow: ChatProvider | null;
  fallback: ChatProvider | null;
  reason: string;
};

export type ChatContextMessage = {
  role: "system" | "user" | "assistant" | "tool";
  content: string;
};
