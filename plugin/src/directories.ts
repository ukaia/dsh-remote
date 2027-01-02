/** Folder browsing for "add project". DSH Desktop only offers a native dialog, which a phone cannot use. */
import { mkdir, readdir, readFile, realpath, stat, writeFile } from 'node:fs/promises'
import { homedir } from 'node:os'
import { join, posix, win32 } from 'node:path'
import { HostError } from './host.ts'

const LIMIT = 1_000
const WINDOWS_RESERVED = /^(?:CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]|CONIN\$|CONOUT\$)(?:\.|$)/i
/** Links Windows keeps for old programs. They are hidden, and opening one is refused. */
const WINDOWS_OLD_LINKS = new Set([
  'application data', 'cookies', 'documents and settings', 'local settings', 'my documents', 'nethood', 'printhood', 'recent', 'sendto', 'start menu', 'templates',
])
const WINDOWS_HIDDEN = new Set(['$recycle.bin', 'appdata', 'system volume information'])

/** `node:path`'s platform rules, pickable so Windows paths are testable on any host. */
function pathRules(platform: NodeJS.Platform): typeof win32 {
  return platform === 'win32' ? win32 : posix
}

export async function listDirectories(requested: unknown): Promise<object> {
  const path = requested === undefined || requested === '' ? homedir() : absolute(requested)
  try {
    const resolved = await realpath(path)
    const names: string[] = []
    for (const entry of await readdir(resolved, { withFileTypes: true })) {
      if (isHiddenFolder(entry.name, entry.isSymbolicLink())) continue
      if (entry.isDirectory()) names.push(entry.name)
      else if (entry.isSymbolicLink() && await stat(join(resolved, entry.name)).then(info => info.isDirectory(), () => false)) names.push(entry.name)
    }
    names.sort((a, b) => a.localeCompare(b, undefined, { numeric: true, sensitivity: 'base' }))
    const { name, parent } = folderLocation(resolved)
    return {
      path: resolved, name, parent, home: homedir(),
      entries: names.slice(0, LIMIT).map(entry => ({ name: entry, path: join(resolved, entry) })), truncated: names.length > LIMIT,
    }
  } catch (error) {
    throw failure(error, path)
  }
}

/** What the computer's own file browser hides. Node cannot read the Windows attribute, so these go by name. */
export function isHiddenFolder(name: string, isLink: boolean, platform: NodeJS.Platform = process.platform): boolean {
  if (name.startsWith('.')) return true
  if (platform !== 'win32') return false
  const lower = name.toLowerCase()
  return WINDOWS_HIDDEN.has(lower) || (isLink && WINDOWS_OLD_LINKS.has(lower))
}

/** The display name and parent of a resolved folder, including Windows drive and UNC roots. */
export function folderLocation(resolved: string, platform: NodeJS.Platform = process.platform): { name: string; parent: string | null } {
  const paths = pathRules(platform)
  // `basename` is empty for "/" and "C:\"; show the root itself instead.
  const name = paths.basename(resolved) || paths.parse(resolved).root || '/'
  const parent = paths.dirname(resolved)
  return { name, parent: parent === resolved ? null : parent }
}

export async function createDirectory(parent: unknown, name: unknown): Promise<object> {
  const directory = absolute(parent)
  if (!folderNameAllowed(name)) {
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

/** A single folder name that cannot escape its parent or fail on this platform's file system. */
export function folderNameAllowed(name: unknown, platform: NodeJS.Platform = process.platform): name is string {
  if (typeof name !== 'string') return false
  const trimmed = name.trim()
  if (trimmed === '' || trimmed === '.' || trimmed === '..' || /[/\\\0]/.test(trimmed)) return false
  if (platform !== 'win32') return true
  // Windows forbids these characters, strips trailing dots, and reserves device names.
  if (/[<>:"|?*\u0000-\u001f]/.test(trimmed) || /[. ]$/.test(trimmed)) return false
  return !WINDOWS_RESERVED.test(trimmed)
}

export function absoluteFolderPath(path: unknown, platform: NodeJS.Platform = process.platform): string {
  if (typeof path === 'string' && pathRules(platform).isAbsolute(path)) return path
  throw new HostError({ code: 'bridge/invalid', message: 'An absolute folder path is required.' })
}

function absolute(path: unknown): string {
  return absoluteFolderPath(path)
}

export function directoryFailureMessage(code: string | undefined, path: string, platform: NodeJS.Platform = process.platform): string {
  if (code === 'EPERM' || code === 'EACCES') {
    return platform === 'darwin'
      ? `macOS does not let DSH read ${path}. Allow it under Privacy & Security on the Mac.`
      : platform === 'win32'
        ? `Windows does not let DSH read ${path}. Check the folder's permissions in Windows.`
        : `This computer does not let DSH read ${path}. Check the folder's permissions.`
  }
  return code === 'ENOENT' ? `${path} does not exist.`
    : code === 'EEXIST' ? `${path} already exists.`
      : `Could not open ${path}.`
}

function failure(error: unknown, path: string): HostError {
  return new HostError({ code: 'bridge/directory', message: directoryFailureMessage((error as NodeJS.ErrnoException).code, path) })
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
  if (typeof path !== 'string' || !pathRules(process.platform).isAbsolute(path)) throw new HostError({ code: 'bridge/invalid', message: 'That is not a folder.' })
  return path
}
