import { createRequire } from 'node:module'

export const inject = ['llm', 'profileContext']

export function apply(ctx) {
  const require = createRequire(ctx.profileContext.installAnchor)
  const { LlmAdapter } = require('@deepseek-ai/dsh-llm')

  class CheckModel extends LlmAdapter {
    async *stream() {
      const text = 'headless task complete'
      yield { type: 'block-start', index: 0, blockType: 'text' }
      yield { type: 'text-delta', index: 0, text }
      yield { type: 'block-end', index: 0, block: { type: 'text', text } }
      yield { type: 'finish', reason: { kind: 'stop' } }
    }
  }

  ctx.llm.registerAdapter(['dsh-nix-test'], new CheckModel())
}
