/**
 * Pictures in a native document (C273). A picture added in the editor is stored as a chat file and
 * the Markdown holds a short reference instead of the picture's bytes:
 *
 *     ![alt text](cerea-file:<sha256>)
 *
 * `<sha256>` is the content hash of the stored file (64 lowercase hex). The page shows it through
 * `/conversation/<id>/output/<sha256>`; the exports read the bytes from the store.
 */
export const FILE_REF_SCHEME = "cerea-file:";
const FILE_REF = /^cerea-file:([0-9a-f]{64})$/;

/** What can be placed in a document: pictures a browser and the exports both show. */
export const PICTURE_MIMES: ReadonlySet<string> = new Set([
	"image/png",
	"image/jpeg",
	"image/gif",
	"image/webp",
]);

export function fileRef(sha256: string): string {
	return `${FILE_REF_SCHEME}${sha256}`;
}

/** The hash a `cerea-file:` reference names, or undefined for any other address. */
export function parseFileRef(reference: string): string | undefined {
	return FILE_REF.exec(reference.trim())?.[1];
}

/** Where the page loads a stored picture from. `base` is the app's base path (may be empty). */
export function fileUrl(base: string, conversationId: string, sha256: string): string {
	return `${base}/conversation/${conversationId}/output/${sha256}`;
}

/**
 * The document's Markdown with each `cerea-file:` reference replaced by the page address of the
 * picture (for showing it); other addresses are left alone. Fenced and inline code are skipped
 * only by the pattern needing a full 64-hex reference, which never occurs in prose by accident.
 */
export function showFileRefs(markdown: string, base: string, conversationId: string): string {
	return markdown.replace(
		/\(cerea-file:([0-9a-f]{64})((?:\s+(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'))?)\)/g,
		(_all, sha: string, title: string) => `(${fileUrl(base, conversationId, sha)}${title})`
	);
}

/** The reverse of `showFileRefs` for one address: the page address back to its reference. */
export function hideFileUrl(url: string, base: string, conversationId: string): string {
	const prefix = fileUrl(base, conversationId, "");
	if (url.startsWith(prefix)) {
		const sha = url.slice(prefix.length).split(/[?#]/)[0];
		if (/^[0-9a-f]{64}$/.test(sha)) return fileRef(sha);
	}
	return url;
}

/**
 * A stored picture's reference replaced by its alt text, for a reader who cannot open the chat's
 * files (a public share link shows the words of a document, not its pictures).
 */
export function withoutFileRefs(markdown: string): string {
	return markdown.replace(
		/!\[((?:[^[\]]|\[[^[\]]*\])*)\]\(\s*cerea-file:[0-9a-f]{64}(?:\s+(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'))?\s*\)/g,
		(_all, alt: string) => alt
	);
}
