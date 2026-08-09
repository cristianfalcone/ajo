export type FileType = 'file' | 'directory' | 'fifo' | 'other'

export type FileStat = {
	size: number
	/** Seconds since the Unix epoch. */
	mtime: number
	type: FileType
	/** Node exposes birth time; the ajo runtime deliberately does not. */
	birthtime?: number
}

export type FileSystemStat = {
	totalBytes: number
	freeBytes: number
}

export type Environment = {
	get(name: string): string | undefined
	/** The ajo face is immutable and throws; callers must only set Node fallbacks. */
	set(name: string, value: string): void
}

export declare const env: Environment
export declare function readText(path: string, options?: { maxBytes?: number }): string
export declare function readRange(path: string, offset: number, length: number): string
export declare function stat(path: string): FileStat
export declare function statfs(path: string): FileSystemStat
export declare function watchDirectory(path: string, callback: () => void): () => void
export declare function writeAtomic(path: string, text: string): void
export declare function writePipe(path: string, text: string): void
export declare function hostname(): string
export declare function uptimeSeconds(): number
export declare function rssBytes(): number
/** Runs on engine shutdown; a no-op on Node, where unref'd timers never block exit. */
export declare function onShutdown(callback: () => void): void
