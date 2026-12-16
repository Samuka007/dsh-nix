#!/usr/bin/env node
/**
 * Build-time profile check: boot a composed profile with dsh's own boot()
 * and dispose immediately. The startup audit throws for inactive required
 * plugins and warns for other inactive plugins. Treat both as failures.
 *
 * Usage: check-profile.mjs <dsh-install> <profile-name> <dsh-home> [args...]
 *   <dsh-install>  the packaged dsh store path (its apps/cli/package.json
 *                  is the install anchor)
 *   <profile-name> the profile directory name under <dsh-home>/profiles
 *   <dsh-home>     a scratch DSH_HOME holding the profile under test
 *   args...        extra command-line args provided via cmdlineArgs
 *                  (web: --port 0 to avoid binding 3080; headless: the task)
 */
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const NAME = 'dsh'
const [install, name, home, ...args] = process.argv.slice(2)
if (!install || !name || !home) {
  console.error('usage: check-profile.mjs <dsh-install> <profile-name> <dsh-home> [args...]')
  process.exit(2)
}
const installAnchor = join(install, 'apps/cli/package.json')
process.env.DSH_HOME = home
const lib = (pkg) => pathToFileURL(join(install, pkg, 'lib/index.js')).href

const { boot, createRuntimeResolution, loadLayeredEnv, loadProfile, PluginPackages, readProfilePatches } =
  await import(lib('packages/boot/app-boot'))
const { provideCmdline } = await import(lib('packages/boot/cmdline'))
const { DSH_LAUNCH_ENVIRONMENT_KEY } =
  await import(lib('packages/util/launch-environment'))

function createAppReady() {
  let ready = false
  const listeners = new Set()
  return {
    service: {
      onReady(listener) {
        if (ready) {
          listener()
          return () => {}
        }
        listeners.add(listener)
        return () => { listeners.delete(listener) }
      },
    },
    commit() {
      ready = true
      for (const listener of listeners) listener()
      listeners.clear()
    },
  }
}

let hasInactiveEntries = false
const originalStderrWrite = process.stderr.write
process.stderr.write = function (chunk, ...rest) {
  if (typeof chunk === 'string' && chunk.includes('did not activate')) {
    hasInactiveEntries = true
  }
  return originalStderrWrite.call(process.stderr, chunk, ...rest)
}

const appReady = createAppReady()
const profile = loadProfile(NAME, name, installAnchor, home)
const rootConfig = join(profile.dir, 'cordis.yml')
const resolution = await createRuntimeResolution({ installAnchor, profile, home })
const profileContext = {
  name,
  dir: profile.dir,
  patchPath: profile.patchPath,
  installAnchor,
  startedBundles: profile.layers.map((layer) => layer.packageName),
  cwd: process.cwd(),
  home,
  overlayPaths: [],
  telemetryDisabledEnv: process.env.DSH_TELEMETRY_DISABLED,
}
const patches = readProfilePatches(NAME, profileContext, profile)

const ctx = await boot(NAME, rootConfig, patches, async (hostCtx) => {
  hostCtx.provide('profileContext', profileContext)
  hostCtx.provide(DSH_LAUNCH_ENVIRONMENT_KEY, loadLayeredEnv(NAME))
  await hostCtx.plugin(PluginPackages, { resolution })
  provideCmdline(hostCtx, { args, exit: () => {}, ready: appReady.service })
})
if (ctx.fiber.state === 2 && ctx.get('loader') !== undefined) {
  appReady.commit()
}
await ctx.fiber.dispose()
if (hasInactiveEntries) {
  process.exit(1)
}
console.log('CHECK-OK')
// A one-shot surface (headless) may have scheduled a fire-and-forget run
// that outlives the tree; the check is about boot, so exit deterministically
// once boot settled and the tree disposed.
process.exit(0)
