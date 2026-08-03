// The k8s-file log envelope, parsed fail-closed like every other projection.
// conmon writes one line per chunk:
//
//     2026-08-03T10:31:15.353529991+00:00 stdout F the App's own text
//
// F is a full line, P a partial chunk of a line too long for one write. The
// envelope is conmon's; the text is the App's and is never interpreted here.
//
// The reader tails a window of the file, so the first line in view may be the
// torn middle of an older write — it is dropped and the tear is reported as
// `clipped`, which the screen turns into words. Retention is the file itself:
// podman truncates the ONE file in place when it reaches its cap, so what
// rotated away is gone, not hidden.

export type LogLine = {
	time: string
	stream: 'stdout' | 'stderr'
	partial: boolean
	text: string
}

export type LogView =
	| { kind: 'missing' }
	| {
		kind: 'ok'
		lines: LogLine[]
		/** Bytes of the whole file on disk, not of the window shown. */
		bytes: number
		/** True when the window starts mid-file: older output exists on disk. */
		clipped: boolean
		/** Lines dropped from the top of the window to honor the line cap. */
		dropped: number
	}

const ENVELOPE = /^(\S+) (stdout|stderr) ([FP]) ?(.*)$/

/**
 * Case-insensitive substring match over the lines IN VIEW — search covers
 * what is retained, never the file: what rotated away cannot be searched,
 * and pretending otherwise would be the search box lying.
 */
export const matchLines = (lines: LogLine[], query: string): LogLine[] => {
	const needle = query.trim().toLowerCase()
	if (!needle) return lines
	return lines.filter(line => line.text.toLowerCase().includes(needle))
}

/**
 * Parses one tail window. `windowStart` says whether the window began at the
 * start of the file — when it did not, the first (likely torn) line is
 * dropped and the view is marked clipped.
 */
export function parseLogWindow(text: string, fileBytes: number, windowStart: boolean, maxLines = 500): LogView {
	let lines = text.split('\n')

	// A trailing newline leaves one empty tail entry; mid-write reads leave a
	// torn last line, which stays visible — it is the newest output there is.
	if (lines.length && lines[lines.length - 1] === '') lines.pop()

	let clipped = !windowStart
	if (!windowStart && lines.length) lines = lines.slice(1)

	let dropped = 0
	if (lines.length > maxLines) {
		dropped = lines.length - maxLines
		lines = lines.slice(dropped)
		clipped = true
	}

	const parsed: LogLine[] = lines.map(line => {
		const match = ENVELOPE.exec(line)
		if (!match) {
			// Not conmon's envelope: shown verbatim, attributed to nothing. A
			// parser that dropped it would be hiding output; one that guessed
			// a stream would be fabricating provenance.
			return { time: '', stream: 'stdout' as const, partial: false, text: line }
		}
		return {
			time: match[1],
			stream: match[2] as 'stdout' | 'stderr',
			partial: match[3] === 'P',
			text: match[4],
		}
	})

	return { kind: 'ok', lines: parsed, bytes: fileBytes, clipped, dropped }
}
