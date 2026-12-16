import { appendFileSync, mkdirSync } from 'node:fs'
import { dirname } from 'node:path'

export function apply(ctx, config) {
  mkdirSync(dirname(config.markerPath), { recursive: true })
  // The CLI leaves process lifetime to the profile. Stand in for a TUI's
  // event loop so the smoke test can request shutdown with SIGTERM.
  const keepAlive = setInterval(() => {}, 60_000)
  ctx.effect(() => () => {
    clearInterval(keepAlive)
    appendFileSync(config.markerPath, `${config.disposedMarker}\n`)
  })
  appendFileSync(config.markerPath, `${config.activatedMarker}\n`)
}
