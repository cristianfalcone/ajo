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

/** Reads a binary window of at most 8 MiB; short reads stop at EOF. */
export declare function readBytes(path: string, offset: number, length: number): Uint8Array
/** Creates a new 0600 file exclusively, then syncs its bytes and parent directory. */
export declare function writeBytesCreate(path: string, bytes: Uint8Array): void
/** Creates one 0700 directory; its parent must exist and the name must be unused. */
export declare function makeDirectory(path: string): void
/** Returns sorted leaf names, refusing directories with more than 4096 entries. */
export declare function listDirectory(path: string): string[]
/** Removes a regular file and syncs its parent; missing names and symlinks are refused. */
export declare function removeFile(path: string): void
/** Hashes ordered regular files in 64 KiB windows, requiring each declared size. */
export declare function sha256Files(files: readonly { path: string; size: number }[]): string
