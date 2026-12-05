import fs from "node:fs";

const graph = JSON.parse(fs.readFileSync("docs/codex/eva-v11-tasks.json", "utf8"));
const state = JSON.parse(fs.readFileSync("docs/codex/eva-v11-status.json", "utf8"));
const status = state.tasks;
const done = (id) => String(status[id] ?? "").startsWith("DONE");
const inProgress = (value) =>
  ["DOING", "REVIEW"].some((prefix) => String(value ?? "").startsWith(prefix));

const ready = graph.tasks.filter(
  (task) => !done(task.id) && !inProgress(status[task.id]) && task.depends_on.every(done),
);

console.log(
  JSON.stringify(
    ready.map(({ id, model, lane, title, depends_on, parallel }) => ({
      id,
      model,
      lane,
      title,
      depends_on,
      parallel,
      currentStatus: status[id] ?? null,
    })),
    null,
    2,
  ),
);
