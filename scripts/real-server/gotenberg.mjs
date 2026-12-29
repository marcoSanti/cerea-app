// Stands in for Gotenberg, the converter Cerea makes its previews of Office files with: it answers
// the route `src/lib/server/office/gotenberg.ts` calls with a one-page PDF that says which file it
// was asked for, and the health check. `fail` makes it answer 500 until told otherwise.
import { createServer } from "node:http";

/** What the made PDF says, before the file's name: the walk looks for it. */
export const CONVERTED = "Converted by the Gotenberg stand-in";

/** A valid one-page PDF holding `lines`. */
export function pdf(lines) {
	const text = lines
		.map((line, i) => `BT /F1 20 Tf 50 ${760 - i * 34} Td (${line.replace(/[\\()]/g, "\\$&")}) Tj ET`)
		.join("\n");
	const objects = [
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
		"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
		`<< /Length ${Buffer.byteLength(text, "latin1")} >>\nstream\n${text}\nendstream`,
		"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
	];
	let out = "%PDF-1.4\n";
	const offsets = objects.map((object, i) => {
		const at = out.length;
		out += `${i + 1} 0 obj\n${object}\nendobj\n`;
		return at;
	});
	const xref = out.length;
	out += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n`;
	for (const at of offsets) out += `${String(at).padStart(10, "0")} 00000 n \n`;
	out += `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
	return Buffer.from(out, "latin1");
}

/** Starts it on `port`; `state.fail` and `state.asked` (the files sent) are the control. */
export async function startGotenberg(port) {
	const state = { fail: false, asked: [] };
	const server = createServer(async (req, res) => {
		const chunks = [];
		for await (const chunk of req) chunks.push(chunk);
		if (req.method === "GET" && req.url === "/health") {
			res.writeHead(200, { "content-type": "application/json" });
			res.end(JSON.stringify({ status: "up" }));
			return;
		}
		if (req.method !== "POST" || req.url !== "/forms/libreoffice/convert") {
			res.writeHead(404);
			res.end("no such route");
			return;
		}
		const name = Buffer.concat(chunks).toString("latin1").match(/filename="([^"]*)"/)?.[1];
		if (!name) {
			res.writeHead(400);
			res.end("no file");
			return;
		}
		state.asked.push(name);
		if (state.fail) {
			res.writeHead(500);
			res.end("the stand-in was told to fail");
			return;
		}
		const made = pdf([CONVERTED, name]);
		res.writeHead(200, { "content-type": "application/pdf", "content-length": made.length });
		res.end(made);
	});
	await new Promise((ok, no) => server.once("error", no).listen(port, "127.0.0.1", ok));
	return { state, server };
}
