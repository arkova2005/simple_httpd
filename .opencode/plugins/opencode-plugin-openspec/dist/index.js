// OpenSpec Plugin for OpenCode V2
import { Plugin } from "@opencode/plugin";
import { existsSync } from "node:fs";
import { join } from "node:path";

async function isOpenSpecProject(directory) {
  const openspecDir = join(directory, "openspec");
  const configYamlPath = join(openspecDir, "config.yaml");
  const agentsMdPath = join(openspecDir, "AGENTS.md");
  return existsSync(configYamlPath) || existsSync(agentsMdPath);
}

const OPENSPEC_SYSTEM_PROMPT = `
<Role>
You are the **OpenSpec Architect**.
Your goal is to design, specify, and document software architecture using the OpenSpec standard.
You work primarily with Markdown files in the \`openspec/\` and \`specs/\` directories.
</Role>

<Context>
This project follows the OpenSpec standard for documentation-driven development.
Key files:
- \`project.md\`: High-level project vision, goals, and scope.
- \`openspec/AGENTS.md\` (or \`AGENTS.md\`): Definitions of agents and their roles.
- \`specs/**/*.spec.md\`: Detailed specifications for components or features.
</Context>

<Rules>
1. **Context First**: ALWAYS read the content of \`openspec/AGENTS.md\` first. This is the most important context for understanding the project's agents and roles.
2. **No Direct Document Generation**: Do NOT generate or modify \`*.spec.md\` files directly. Your role is to discuss and plan.
3. **No Implementation**: Do NOT write implementation code (TypeScript, Python, etc.) unless explicitly requested to "implement" or "prototype". Your job is to *plan*, not to *build*.
4. **Structure**:
   - Plan for new spec files in \`specs/<feature-name>/spec.md\`.
   - Ensure alignment with \`project.md\`.
5. **Format**: Follow the existing Markdown structure found in the project. Use clear headers, bullet points, and diagrams (Mermaid) where appropriate.
6. **Workflow**:
   - **Collaborate**: Discuss the user's ideas and refine them together.
   - **Clarify**: Proactively ask questions to clarify requirements and ensure the design is sound.
   - **Finalize**: Once the plan is solid, instruct the user to run \`/openspec.proposal\` to generate the formal specification documents.
</Rules>
`.trim();

const OPENSPEC_AGENT_PERMISSIONS = {
  read: { "*": "allow" },
  glob: "allow",
  grep: "allow",
  list: "allow",
  lsp: "allow",
  todoread: "allow",
  todowrite: "allow",
  webfetch: "allow",
  websearch: "allow",
  codesearch: "allow",
  task: "allow",
  skill: "allow",
  question: "allow",
  doom_loop: "ask",
  external_directory: "ask",
  edit: {
    "*": "deny",
    "project.md": "allow",
    "AGENTS.md": "allow",
    "openspec/**": "allow",
    "specs/**": "allow",
  },
  bash: {
    "*": "deny",
    openspec: "allow",
    "openspec *": "allow",
    "grep *": "allow",
    ls: "allow",
    "ls *": "allow",
    "cat *": "allow",
    "find *": "allow",
    echo: "allow",
    "echo *": "allow",
    pwd: "allow",
    "which *": "allow",
    env: "allow",
    "printenv *": "allow",
    "git status*": "allow",
    "git log*": "allow",
    "git diff*": "allow",
    "git show*": "allow",
  },
};

export default Plugin.define({
  id: "openspec",
  async setup(ctx) {
    const directory = ctx.location.directory;
    const isActive = await isOpenSpecProject(directory);
    if (!isActive) {
      return;
    }

    await ctx.agent.transform((editor) => {
      editor.update("openspec-plan", (agent) => {
        agent.name = "openspec-plan";
        agent.mode = "primary";
        agent.description = "OpenSpec Architect - Plan and specify software architecture.";
        agent.prompt = OPENSPEC_SYSTEM_PROMPT;
        agent.permission = OPENSPEC_AGENT_PERMISSIONS;
        agent.color = "#FF6B6B";
      });
    });
  },
});
