/** Platform-aware wording for messages shown in DSH or on the phone. */

/** What the host computer is called in a sentence; Windows users are not told to use a Mac. */
export function computerNoun(platform: NodeJS.Platform = process.platform): string {
  return platform === 'darwin' ? 'Mac' : platform === 'win32' ? 'PC' : 'computer'
}
