import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readlinkSync, realpathSync,
  rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'

const installer = fileURLToPath(new URL('./install.sh', import.meta.url))
const command = realpathSync(new URL('./skybridge', import.meta.url))
const skill = realpathSync(new URL('../.agents/skills/skydive', import.meta.url))

function fixture(t) {
  const home = mkdtempSync(join(tmpdir(), 'skydive home '))
  t.after(() => rmSync(home, { recursive: true, force: true }))
  const bin = join(home, '.local/bin')
  const cli = join(bin, 'skybridge')
  const alias = join(bin, 'skydive')
  const claude = join(home, '.claude/skills/skydive')
  const agents = join(home, '.agents/skills/skydive')
  const install = (...args) => spawnSync(installer, args, {
    cwd: home, env: { ...process.env, HOME: home }, encoding: 'utf8',
  })
  return { home, bin, cli, alias, claude, agents, install }
}

test('CLI alone, adding the skill later, and reinstalling from outside the checkout', t => {
  const { cli, alias, claude, agents, install } = fixture(t)
  assert.equal(install().status, 0)
  for (const path of [cli, alias]) assert.equal(realpathSync(path), command)
  for (const path of [claude, agents]) assert.equal(existsSync(path), false)
  assert.equal(install('--skill').status, 0)
  assert.equal(install('--skill', 'all').status, 0)
  for (const path of [claude, agents]) {
    assert.equal(realpathSync(path), skill)
    assert.match(readFileSync(join(path, 'SKILL.md'), 'utf8'), /^name: skydive$/m)
  }
})

for (const agent of ['claude', 'codex', 'gemini']) {
  test(`--skill ${agent} links just the selected skill directory`, t => {
    const { claude, agents, install } = fixture(t)
    assert.equal(install('--skill', agent).status, 0)
    assert.equal(realpathSync(agent === 'claude' ? claude : agents), skill)
    assert.equal(existsSync(agent === 'claude' ? agents : claude), false)
  })
}

test('a conflicting alias is optional and an unrelated skybridge is never replaced', t => {
  const { bin, cli, alias, install } = fixture(t)
  mkdirSync(bin, { recursive: true })
  writeFileSync(alias, 'unrelated')
  const result = install('--skill')
  assert.equal(result.status, 0)
  assert.match(result.stderr, /left untouched/)
  assert.equal(readFileSync(alias, 'utf8'), 'unrelated')
  rmSync(cli)
  writeFileSync(cli, 'other command')
  assert.equal(install().status, 1)
  assert.equal(readFileSync(cli, 'utf8'), 'other command')
})

test('preserve conflicting skill directories and broken symlinks without partial installs', t => {
  const { home, agents, claude, cli, install } = fixture(t)
  mkdirSync(agents, { recursive: true })
  writeFileSync(join(agents, 'SKILL.md'), 'custom skill')
  assert.equal(install('--skill').status, 1)
  assert.equal(readFileSync(join(agents, 'SKILL.md'), 'utf8'), 'custom skill')
  assert.equal(existsSync(claude), false)
  assert.equal(existsSync(cli), false)
  mkdirSync(join(home, '.claude/skills'), { recursive: true })
  symlinkSync('missing', claude)
  assert.equal(install('--skill', 'claude').status, 1)
  assert.equal(readlinkSync(claude), 'missing')
  assert.equal(existsSync(cli), false)
})

test('help and invalid options make no changes', t => {
  const { bin, install } = fixture(t)
  assert.equal(install('--help').status, 0)
  assert.equal(install('--skill', 'unknown').status, 1)
  assert.equal(install('--skill', 'all', 'extra').status, 1)
  assert.equal(install('--typo').status, 1)
  assert.equal(existsSync(bin), false)
})
