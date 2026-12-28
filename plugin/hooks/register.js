// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

// Tells coffee-bar what each request to the model cost: the model and four counts.
// It reads no message and no reply, and changes nothing of either.
export function register(on) {
  on('turn.step', async function* ($, step, next) {
    const answer = yield* next(step)
    try {
      await handOver($, step.agentId, answer.usage)
    } catch {
      // A count is no reason to disturb the agent.
    }
    return answer
  })
}

async function handOver($, agent, usage) {
  if (!usage) return
  const { CLAUDE_PLUGIN_ROOT: plugin } = await $.process.hookEnv()
  if (!plugin) return
  const event = {
    hook_event_name: 'PostModelRequest',
    session_id: await $.session.id(),
    cwd: await $.session.root(),
    agent_id: agent ?? null,
    model: usage.model,
    usage: {
      input_tokens: usage.input_tokens,
      output_tokens: usage.output_tokens,
      cache_read_input_tokens: usage.cache_read_input_tokens,
      cache_creation_input_tokens: usage.cache_creation_input_tokens,
    },
  }
  await $.process.run([`${plugin}/scripts/coffeebar`, 'hook', '--tool=claude-code'],
    { stdin: JSON.stringify(event), timeoutMs: 1500 })
}
