/** Folder browsing for "add project". DSH Desktop only offers a native Mac dialog, which a phone cannot use. */
import { mkdir, readdir, readFile, realpath, stat, writeFile } from 'node:fs/promises'
import { homedir } from 'node:os'
import { basename, dirname, isAbsolute, join } from 'node:path'
import { HostError } from './host.ts'

const LIMIT = 1_000

export async function listDirectories(requested: unknown): Promise<object> {
  const path = requested === undefined || requested === '' ? homedir() : absolute(requested)
  try {
    const resolved = await realpath(path)
    const names: string[] = []
    for (const entry of await readdir(resolved, { withFileTypes: true })) {
      if (entry.name.startsWith('.')) continue
      if (entry.isDirectory()) names.push(entry.name)
      else if (entry.isSymbolicLink() && await stat(join(resolved, entry.name)).then(info => info.isDirectory(), () => false)) names.push(entry.name)
    }
    names.sort((a, b) => a.localeCompare(b, undefined, { numeric: true, sensitivity: 'base' }))
    const parent = dirname(resolved)
    return {
      path: resolved, name: basename(resolved) || '/', parent: parent === resolved ? null : parent, home: homedir(),
      entries: names.slice(0, LIMIT).map(name => ({ name, path: join(resolved, name) })), truncated: names.length > LIMIT,
    }
  } catch (error) {
    throw failure(error, path)
  }
}

export async function createDirectory(parent: unknown, name: unknown): Promise<object> {
  const directory = absolute(parent)
  if (typeof name !== 'string' || name.trim() === '' || /[/\\\0]/.test(name) || name === '.' || name === '..') {
    throw new HostError({ code: 'bridge/invalid', message: 'That folder name is not allowed.' })
  }
  const path = join(directory, name.trim())
  try {
    await mkdir(path)
    return { path }
  } catch (error) {
    throw failure(error, path)
  }
}

function absolute(path: unknown): string {
  if (typeof path === 'string' && isAbsolute(path)) return path
  throw new HostError({ code: 'bridge/invalid', message: 'An absolute folder path is required.' })
}

function failure(error: unknown, path: string): HostError {
  const code = (error as NodeJS.ErrnoException).code
  const message = code === 'EPERM' || code === 'EACCES' ? `macOS does not let DSH read ${path}. Allow it under Privacy & Security on the Mac.`
    : code === 'ENOENT' ? `${path} does not exist.`
      : code === 'EEXIST' ? `${path} already exists.`
        : `Could not open ${path}.`
  return new HostError({ code: 'bridge/directory', message })
}

const INSTRUCTION_FILES = ['AGENTS.md', 'CLAUDE.md']
const INSTRUCTION_LIMIT = 64_000

/** The instructions DSH reads from a project's folder. */
export async function readInstructions(path: unknown): Promise<{ file: string; text: string }> {
  const folder = projectFolder(path)
  for (const file of INSTRUCTION_FILES) {
    try {
      return { file, text: (await readFile(join(folder, file), 'utf8')).slice(0, INSTRUCTION_LIMIT) }
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw new HostError({ code: 'bridge/unreadable', message: `Could not read ${file}.` })
    }
  }
  return { file: INSTRUCTION_FILES[0]!, text: '' }
}

/** Writes back to the file that was read, or makes AGENTS.md. */
export async function saveInstructions(path: unknown, text: unknown): Promise<{ file: string }> {
  if (typeof text !== 'string' || text.length > INSTRUCTION_LIMIT) throw new HostError({ code: 'bridge/invalid', message: 'These instructions are too long.' })
  const { file, text: before } = await readInstructions(path)
  if (text !== before) await writeFile(join(projectFolder(path), file), text)
  return { file }
}

function projectFolder(path: unknown): string {
  if (typeof path !== 'string' || !isAbsolute(path)) throw new HostError({ code: 'bridge/invalid', message: 'That is not a folder.' })
  return path
}
