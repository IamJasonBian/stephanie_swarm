// Document → markdown conversion via the docling worker in services/converter.
// Accepts a URL/path source, or base64 file data (written to a temp file).
// The Python worker is a subprocess per conversion; the contract is
// "source in, markdown on stdout", so Marker can be swapped in convert.py
// without touching this file.

import { execFile } from "node:child_process";
import { mkdtemp, writeFile, rm, access, realpath } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join, dirname, basename, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { BackendUnavailable } from "./ollama.ts";

const here = dirname(fileURLToPath(import.meta.url));
const CONVERTER_DIR = process.env.CONVERTER_DIR ?? join(here, "..", "..", "..", "converter");
const PYTHON = join(CONVERTER_DIR, ".venv", "bin", "python");
const SCRIPT = join(CONVERTER_DIR, "convert.py");
const CONVERT_TIMEOUT_MS = 300_000;

export interface DocumentInput {
  // Either a URL/local path...
  source?: string;
  // ...or inline base64 content with a filename (extension drives format detection).
  filename?: string;
  data?: string;
}

// Local-path sources are confined to allowlisted roots so a caller can't
// turn /v1/convert into "read any file on this machine as markdown".
// Roots: CONVERTER_ALLOWED_ROOTS (colon-separated) else [tmpdir,
// ~/Documents]. URL sources (http/https) are passed through for docling to
// fetch. Sensitive segments (.ssh, .aws, …) and .env* files are refused
// even inside a root.
const DENY_SEGMENTS = new Set([".ssh", ".aws", ".gnupg", ".azure", ".kube"]);

function allowedRoots(): string[] {
  const custom = process.env.CONVERTER_ALLOWED_ROOTS;
  if (custom?.trim()) return custom.split(":").filter(Boolean).map((p) => resolve(p));
  // "/tmp" alongside tmpdir(): on macOS node tmpdir() is the per-user
  // $TMPDIR while /tmp is its own symlink (→ /private/tmp) — roots are
  // realpath'd below, so listing both keeps /tmp/... sources working.
  return [tmpdir(), "/tmp", join(homedir(), "Documents")];
}

async function checkedLocalPath(source: string): Promise<string> {
  const lexical = resolve(source);
  let real = lexical;
  try {
    real = await realpath(lexical);
  } catch {
    // Nonexistent (or dangling) path: canonicalize the parent dir so e.g.
    // /tmp/x.pdf compares correctly against a realpath'd /private/tmp root;
    // docling will error on the missing file itself.
    try {
      real = join(await realpath(dirname(lexical)), basename(lexical));
    } catch {
      // Parent missing too — confine on the lexical path as-is.
    }
  }
  const roots: string[] = [];
  for (const root of allowedRoots()) {
    try {
      roots.push(await realpath(root));
    } catch {
      roots.push(root);
    }
  }
  if (!roots.some((root) => real === root || real.startsWith(root + sep))) {
    throw new Error(
      `local document source is outside the allowed roots (${roots.join(", ")}); ` +
        `set CONVERTER_ALLOWED_ROOTS to allow it, or send the file as base64 filename+data`
    );
  }
  const segments = real.split(sep);
  if (segments.some((s) => DENY_SEGMENTS.has(s)) || basename(real).startsWith(".env")) {
    throw new Error("refusing to convert a sensitive path");
  }
  return real;
}

export async function converterReady(): Promise<boolean> {
  try {
    await access(PYTHON);
    return true;
  } catch {
    return false;
  }
}

function runWorker(source: string): Promise<string> {
  return new Promise((resolve, reject) => {
    execFile(
      PYTHON,
      [SCRIPT, source],
      { timeout: CONVERT_TIMEOUT_MS, maxBuffer: 50 * 1024 * 1024 },
      (err, stdout, stderr) => {
        if (err) {
          reject(new BackendUnavailable("converter", (stderr || err.message).slice(-500)));
        } else {
          resolve(stdout);
        }
      }
    );
  });
}

export async function convertDocument(doc: DocumentInput): Promise<{ name: string; markdown: string }> {
  // Confine local paths BEFORE the readiness check so a refused path gets a
  // clear 400 even on a node without the docling venv.
  let resolvedSource: string | undefined;
  if (doc.source) {
    resolvedSource = /^https?:\/\//i.test(doc.source)
      ? doc.source
      : await checkedLocalPath(doc.source);
  }

  if (!(await converterReady())) {
    throw new BackendUnavailable("converter", "docling venv missing — run services/converter setup (uv venv + uv pip install docling)");
  }

  if (resolvedSource) {
    return { name: doc.source!, markdown: await runWorker(resolvedSource) };
  }

  if (doc.filename && doc.data) {
    const safeName = basename(doc.filename);
    const dir = await mkdtemp(join(tmpdir(), "hermes-convert-"));
    const filePath = join(dir, safeName);
    try {
      await writeFile(filePath, Buffer.from(doc.data, "base64"));
      return { name: safeName, markdown: await runWorker(filePath) };
    } finally {
      await rm(dir, { recursive: true, force: true }).catch(() => {});
    }
  }

  throw new Error("document needs either 'source' (URL/path) or 'filename' + 'data' (base64)");
}
