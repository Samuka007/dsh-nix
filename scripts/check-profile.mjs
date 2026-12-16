#!/usr/bin/env node
/**
 * Boot a composed profile and reject inactive plugins, including warnings.
 * Wait for a headless task to finish before disposing the profile.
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

const { promise: exited, resolve: exit } = Promise.withResolvers()
const ctx = await boot(NAME, rootConfig, patches, async (hostCtx) => {
  hostCtx.provide('profileContext', profileContext)
  hostCtx.provide(DSH_LAUNCH_ENVIRONMENT_KEY, loadLayeredEnv(NAME))
  await hostCtx.plugin(PluginPackages, { resolution })
  provideCmdline(hostCtx, { args, exit, ready: appReady.service })
})
try {
  if (hasInactiveEntries) throw new Error('Profile has inactive plugins')
  if (ctx.fiber.state !== 2 || ctx.get('loader') === undefined) {
    throw new Error('Profile did not finish starting')
  }
  appReady.commit()

  // The headless runner creates its agent asynchronously after boot.
  // Disposing the tree first would unregister the agent factory.
  if (ctx.get('headlessStartup') !== undefined) {
    const status = await exited
    if (status !== 0) {
      throw new Error(`Headless task exited with status ${status}`)
    }
  }
} finally {
  await ctx.fiber.dispose()
}
console.log('CHECK-OK')
