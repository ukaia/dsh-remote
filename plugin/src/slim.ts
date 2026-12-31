/**
 * Trim chat history before it crosses the network. DSH's journal repeats every
 * model answer as raw stream chunks and stores whole tool schemas and prompts;
 * the app shows none of that, and it is most of the bytes in a long chat.
 */

const TEXT_LIMIT = 24_000
const KEPT = new Set([
  'turn/start', 'turn/end', 'user/message', 'assistant/message', 'tool/result',
  'session/title', 'command/run', 'command/done', 'compaction/start', 'compaction/end', 'compaction/summary',
  'workspace/changes',
])

/** Looks up the files one `workspace/changes` event announced; undefined once DSH no longer keeps them. */
export type ChangesLookup = (seq: number) => { files: unknown[]; total: number; added: number; deleted: number } | undefined

type Json = Record<string, any>

/** Trim a `session/follow` item. Returns undefined when the app has no use for it. */
export function slimFollow(item: unknown, changes?: ChangesLookup): unknown {
  const frame = item as Json
  if (frame.type === 'snapshot') {
    return { ...frame, ...slimRecords(frame.records, changes), projections: { ...frame.projections, values: slimValues(frame.projections?.values) } }
  }
  if (frame.type === 'event') {
    const event = slimEvent(frame.event, changes)
    return event === undefined ? undefined : { type: 'event', event }
  }
  return item
}

/** Trim one `session/events` page. */
export function slimPage(page: unknown, changes?: ChangesLookup): unknown {
  return { ...page as Json, ...slimRecords((page as Json).records, changes) }
}

/** Trim `session/list`: the app's chat list needs a title and a preview, not every turn's outline. */
export function slimList(list: unknown): unknown {
  const { items, ...rest } = list as Json
  if (!Array.isArray(items)) return list
  return {
    ...rest,
    items: items.map((item: Json) => ({ ...item, projections: { ...item.projections, values: slimValues(item.projections?.values) } })),
  }
}

/** Trim a `session/control` item. Token counters tick many times per turn; those the app does not show are dropped. */
export function slimControl(item: unknown): unknown {
  const frame = item as Json
  if (frame.type === 'baseline') {
    const projections: Json = {}
    for (const [id, entry] of Object.entries<Json>(frame.value?.projections ?? {})) {
      projections[id] = { asOfSeq: entry.asOfSeq, values: slimValues(entry.values) }
    }
    return { ...frame, value: { ...frame.value, projections } }
  }
  if (frame.type === 'projection') {
    const values = slimValues(Object.fromEntries((frame.changes as Json[]).map(change => [change.key, change.val])))
    const changes = Object.entries(values).map(([key, val]) => ({ key, val }))
    return changes.length === 0 ? undefined : { ...frame, changes }
  }
  return item
}

const VALUES = new Set([
  'title', 'modelSelection', 'permissions', 'userQuestions', 'inbox', 'goal', 'todos', 'plan', 'tokenUsage',
  'contextPressure', 'agentPreset', 'agentPresetSelectable', 'sessionListMetadata', 'workingDirectory',
])

function slimValues(values: Json | undefined): Json {
  const kept: Json = {}
  for (const [key, value] of Object.entries(values ?? {})) {
    if (key === 'turnOutline') {
      const turn = Array.isArray(value) ? value.findLast((entry: Json) => entry.response || entry.prompt) : undefined
      if (turn !== undefined) kept.preview = String(turn.response || turn.prompt).slice(0, 200)
    } else if (key === 'userQuestions') {
      kept[key] = { active: value?.active ?? [] }
    } else if (VALUES.has(key)) kept[key] = value
  }
  return kept
}

/** `firstSeq` keeps paging exact even when the earliest records were dropped. */
function slimRecords(records: Json[], changes?: ChangesLookup): Json {
  return {
    firstSeq: records[0]?.event?.seq ?? null,
    records: records.flatMap((record) => {
      const event = slimEvent(record.event, changes)
      return event === undefined ? [] : [{ type: 'event', event }]
    }),
  }
}

function slimEvent(event: Json, changes?: ChangesLookup): Json | undefined {
  if (!KEPT.has(event.type)) return undefined
  // A replacement rewrites what the model sees (compaction), not what was said.
  if (typeof event.surfaceOp === 'object') return undefined
  const { type, seq, time, data } = event
  if (type === 'workspace/changes') {
    const summary = changes?.(seq)
    if (summary === undefined || summary.total === 0) return undefined
    const { files, total, added, deleted } = summary
    return { type, seq, time, data: { turn: data.turn, files, total, added, deleted } }
  }
  if (type === 'user/message') {
    // Injected context (reminders, skills, clocks) is not something the person wrote.
    if (data.source?.kind !== 'user') return undefined
    return { type, seq, time, data: { id: data.id, source: { kind: 'user', rpcId: data.source.rpcId }, content: slimBlocks(data.content) } }
  }
  if (type === 'assistant/message') {
    const { turn, step, message, usage, interrupted } = data
    return {
      type, seq, time,
      data: { turn, step, usage, interrupted, message: { id: message.id, model: message.source?.model, content: slimBlocks(message.content) } },
    }
  }
  if (type === 'tool/result') {
    const { turn, step, message, error } = data
    return {
      type, seq, time,
      data: { turn, step, error, message: { toolCallId: message.toolCallId, isError: message.isError, content: slimBlocks(message.content) } },
    }
  }
  return { type, seq, time, data }
}

function slimBlocks(blocks: unknown): unknown {
  if (!Array.isArray(blocks)) return []
  return blocks.map((block: Json) => {
    const field = block.type === 'tool-call' ? 'arguments' : 'text'
    const text = block[field]
    if (typeof text !== 'string' || text.length <= TEXT_LIMIT) return block
    // Cut tool arguments would no longer be JSON, so the app reads `truncated` and shows them as text.
    return { ...block, [field]: text.slice(0, TEXT_LIMIT), truncated: text.length }
  })
}
