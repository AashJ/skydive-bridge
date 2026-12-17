#!/usr/bin/env node
import { fork, spawn, spawnSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { lstatSync, mkdirSync, readdirSync } from 'node:fs'
import { homedir } from 'node:os'
import { createConnection, createServer } from 'node:net'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'

const usage = `Skydive Bridge — use skydive or skybridge from the terminal

  skydive check
  skydive ask [--async] "task"
  skydive reply ID [--question QUESTION_ID] [--async] "answer"
  skydive status [ID]
  skydive wait ID
  skydive end ID

Use - for text on stdin. Commands return JSON. Use --async to get a conversation
ID immediately, then wait for the result. Reply with the same conversation ID
and the latest question ID. Questions and results expire after five minutes.
Skydive returns questions and answers in task titles. Keep replies short
and non-sensitive. Skydive may retain prompts and answers.
Check the Mac before retrying an uncertain submission.`

process.umask(0o077)
const directory = join(homedir(), '.skydive-sessions')
const uuid = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/
const bridge = fileURLToPath(new URL('../bridge/ask', import.meta.url))
const fail = (code, text, delivery = 'not_sent') => ({ type: 'error', code, text, delivery })
const uncertain = () => fail('unconfirmed', 'Check Skydive before retrying. Delivery is uncertain.', 'unknown')

function socketPath(id) {
  if (!uuid.test(id)) throw new Error('Expected the conversation ID from skydive ask.')
  const path = join(directory, id)
  if (Buffer.byteLength(path) > 103) throw new Error('Session socket path is too long.')
  return path
}

// Only the detached worker owns the JSONL pipe. One worker handles one conversation.
// Answers remain available to reconnecting clients without keeping the desktop locked.
function serve(id) {
  let child, pending, turn, timer, busy = false, closed = false
  let state = { type: 'starting' }
  const waiters = new Set()
  const server = createServer(socket => {
    let request = ''
    socket.setEncoding('utf8')
    socket.on('error', () => socket.destroy())
    socket.setTimeout(5000, () => socket.destroy())
    socket.on('close', () => waiters.delete(socket))
    socket.on('data', chunk => {
      request += chunk
      if (Buffer.byteLength(request) > 32768) return socket.destroy()
      if (!request.includes('\n')) return
      socket.pause()
      socket.setTimeout(0)
      try { handle(socket, JSON.parse(request)) }
      catch { send(socket, fail('invalid_request', 'Invalid request.')) }
    })
  })

  function send(socket, data) {
    socket.end(JSON.stringify({ conversationId: id, ...data }) + '\n')
  }

  function release() {
    const proc = child
    child = undefined
    if (!proc) return
    proc.stdin.end()
    const kill = setTimeout(() => proc.kill(), 1500)
    proc.once('close', () => clearTimeout(kill))
  }

  function stop() {
    clearTimeout(timer)
    release()
    for (const socket of waiters) send(socket, uncertain())
    waiters.clear()
    server.close()
  }

  function finish(event) {
    clearTimeout(timer)
    turn = undefined
    if (event.type === 'question') pending = event.id
    else if (!(pending && event.type === 'error' && event.delivery === 'not_sent'
               && ['too_long', 'invalid_text'].includes(event.code))) {
      pending = undefined
      release()
      closed = true
    }
    state = { ...event, questionId: pending }
    for (const socket of waiters) send(socket, state)
    waiters.clear()
    timer = setTimeout(stop, 300_000)
  }

  function startBridge() {
    const proc = spawn(bridge, ['--jsonl'], {
      env: { HOME: homedir(), USER: process.env.USER, TMPDIR: process.env.TMPDIR,
        PATH: '/usr/bin:/bin:/usr/sbin:/sbin', SKYDIVE_REPLY_TIMEOUT: '120' },
      stdio: 'pipe',
    })
    child = proc
    proc.stderr.on('data', chunk => { if (chunk.toString().includes('already in use')) busy = true })
    proc.on('error', () => { if (child === proc) finish(fail('launch', 'Could not start bridge.')) })
    proc.stdin.on('error', () => {}) // close reports the outcome, including lock contention
    proc.once('close', () => {
      if (child !== proc) return
      child = undefined
      finish(busy ? fail('busy', 'Skydive is already in use.') : uncertain())
    })
    createInterface({ input: proc.stdout, crlfDelay: Infinity }).on('line', line => {
      if (child !== proc) return
      let event
      try { event = JSON.parse(line) } catch { return finish(uncertain()) }
      if (!turn || event?.id !== turn || !['question', 'answer', 'error'].includes(event.type)
          || typeof event.text !== 'string' || !['submitted', 'unknown', 'not_sent'].includes(event.delivery)
          || (event.type !== 'error' && event.delivery !== 'submitted')) return finish(uncertain())
      finish(event)
    })
  }

  function handle(socket, request) {
    const { op, text, questionId, async } = request
    if (op === 'status' || (op === 'wait' && !turn)) return send(socket, state)
    if (op === 'wait') return waiters.add(socket)
    if (turn) return send(socket, fail('busy', 'A turn is running. Use wait.'))
    if (op === 'end') {
      send(socket, { type: 'ended', text: 'Released. This cannot undo a desktop action.' })
      return stop()
    }
    if (closed || (pending ? op !== 'reply' : op !== 'ask') || (questionId && questionId !== pending))
      return send(socket, fail('wrong_turn', 'No matching pending question. Check status.'))
    if (!validText(text)) return send(socket, fail('invalid_text', 'Invalid prompt.'))
    clearTimeout(timer)
    if (!child) startBridge()
    turn = randomUUID()
    state = { type: 'running', id: turn }
    timer = setTimeout(() => finish(uncertain()), 150_000)
    child.stdin.write(JSON.stringify({ id: turn, replyTo: pending, text }) + '\n')
    if (async) send(socket, state)
    else waiters.add(socket)
  }

  timer = setTimeout(stop, 10_000)
  server.listen(socketPath(id), () => {
    process.send('ready')
    process.disconnect()
  })
  process.once('SIGTERM', stop)
  process.once('SIGINT', stop)
}

function validText(text) {
  return typeof text === 'string' && text.trim() && !text.includes('\0') && Buffer.byteLength(text) <= 4096
}

async function request(id, message) {
  const socket = createConnection(socketPath(id))
  socket.setTimeout(160_000, () => socket.destroy(new Error('Timeout')))
  try {
    await once(socket, 'connect')
    socket.write(JSON.stringify(message) + '\n')
    socket.setEncoding('utf8')
    let reply = ''
    for await (const chunk of socket) reply += chunk
    return JSON.parse(reply)
  } catch (error) {
    const missing = ['ENOENT', 'ECONNREFUSED'].includes(error.code)
    return { conversationId: id, ...(missing
      ? fail('missing', 'Session unavailable or expired. Check Skydive before retrying.')
      : uncertain()) }
  } finally { socket.destroy() }
}

async function main([op, ...args]) {
  if (!op || op === '--help' || op === '-h') return console.log(usage)
  if (op === 'check' && (!args.length || (args.length === 1 && args[0] === '--title'))) {
    const check = spawnSync(bridge, ['--check'], { encoding: 'utf8', timeout: 30_000 })
    const text = [check.stdout, check.stderr].filter(Boolean).join('').trim() || 'Unable to check Skydive Relay.'
    return check.status === 0 ? { type: 'check', text } : fail('check', text)
  }
  mkdirSync(directory, { recursive: true, mode: 0o700 })
  const info = lstatSync(directory)
  if (!info.isDirectory() || info.uid !== process.getuid() || (info.mode & 0o077))
    throw new Error('Session directory must be private and owned by this account.')
  if (op === '--worker' && process.send) return serve(args[0])
  if (op === 'status' && !args.length) {
    const sessions = []
    for (const id of readdirSync(directory).filter(name => uuid.test(name))) {
      const result = await request(id, { op })
      if (result.code !== 'missing') sessions.push({ conversationId: id, type: result.type })
    }
    return { sessions }
  }
  const id = op === 'ask' ? randomUUID() : args.shift()
  if (!['ask','reply','wait','end','status'].includes(op) || !id) throw new Error(usage)
  socketPath(id)
  const message = { op }
  if (op === 'ask' || op === 'reply') {
    while (args[0]?.startsWith("--")) {
      const flag = args.shift()
      if (flag === '--async') message.async = true
      else if (op === 'ask' && flag === '--title') continue // Legacy spelling, now the default.
      else if (op === 'reply' && flag === '--question' && uuid.test(args[0])) message.questionId = args.shift()
      else throw new Error(usage)
    }
    if (args.length !== 1) throw new Error(usage)
    message.text = args.shift()
    if (message.text === '-') {
      message.text = ''
      process.stdin.setEncoding('utf8')
      for await (const chunk of process.stdin) {
        message.text += chunk
        if (Buffer.byteLength(message.text) > 4096) break
      }
    }
    if (!validText(message.text)) throw new Error('Supply nonblank text up to 4096 UTF-8 bytes without NUL.')
  }
  if (args.length) throw new Error(usage)
  if (op === 'ask') {
    const worker = fork(fileURLToPath(import.meta.url), ['--worker', id], {
      cwd: homedir(), detached: true, stdio: ['ignore', 'ignore', 'ignore', 'ipc'], execArgv: [],
    })
    worker.unref()
    await Promise.race([
      once(worker, 'message'),
      once(worker, 'exit').then(() => { throw new Error('Could not start local session.') }),
    ])
  }
  return request(id, message)
}

main(process.argv.slice(2)).then(result => {
  if (!result) return
  console.log(JSON.stringify(result))
  if (result.type === 'error') process.exitCode = 1
}).catch(error => {
  console.log(JSON.stringify(fail('cli', error.message)))
  process.exitCode = 1
})
