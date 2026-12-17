import { lstatSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

// Codex can start the server outside the checkout. Keep machine paths local.
const directory = new URL('../.codex/', import.meta.url)
const file = new URL('config.toml', directory)
const server = fileURLToPath(new URL('server.mjs', import.meta.url))
const config = `[mcp_servers.skydive]
command = ${JSON.stringify(process.execPath)}
args = [${JSON.stringify(server)}]
tool_timeout_sec = 180
default_tools_approval_mode = "prompt"
`

mkdirSync(directory, { recursive: true, mode: 0o700 })
if (!lstatSync(new URL('../.codex', import.meta.url)).isDirectory()) {
  throw new Error('Expected a project .codex directory. Refusing to follow a symlink.')
}
try {
  writeFileSync(file, config, { flag: 'wx', mode: 0o600 })
  console.log('Configured Skydive in this checkout’s .codex/config.toml.')
} catch (error) {
  if (error.code !== 'EEXIST') throw error
  if (lstatSync(file).isFile() && readFileSync(file, 'utf8') === config) {
    console.log('Skydive is already configured for this checkout.')
  } else {
    console.error('Left the existing .codex/config.toml untouched. Merge these project settings manually.\n\n' + config)
    process.exitCode = 1
  }
}
