import { ConvexError } from "convex/values";
import type { Doc, Id } from "./_generated/dataModel";
import type { QueryCtx } from "./_generated/server";

/** This server's version: a release's, set by init from its image (spec: Updates), or `dev`. */
export const serverVersion = () => process.env.SERVER_VERSION ?? "dev";

export const DAY_MS = 24 * 60 * 60 * 1000;
export const EXPIRY_MS = 3 * DAY_MS; // R23: a session with no activity for 3 days is deleted
export const WEB_LINK_MS = 60 * 1000; // R3: the app's link to the page, valid once
export const WEB_SIGN_IN_MS = 12 * 60 * 60 * 1000;
export const UPLOAD_LINK_SECONDS = 300;
export const UPLOAD_LINKS_AHEAD_MS = 60 * 1000; // how far ahead a session records its upload links' end
export const AUDIO_LINK_SECONDS = 300;
export const LINK_MARGIN_MS = 60_000; // clock skew between this server and the file store, past a link's end
export const MAX_AUDIO_BYTES = 32 * 1024 * 1024; // ~17 minutes of 16 kHz mono 16-bit; dictations are short
export const MAX_TEXT = 20_000;
// A manifest's takes are stored within seconds; one still importing after this lost its request and is deleted.
export const IMPORT_MS = 15 * 60 * 1000;

// Training and spend (R28..R30). The trainer's GPU (an A100 80 GB on Modal) is billed per second;
// this rate is an upper bound for it, so a reservation is never smaller than the real cost.
export const RUN_GRACE_MS = 30 * 60 * 1000; // pushing, queueing and slack: past max_seconds plus this, the server stops waiting
export const GPU_CENTS_PER_HOUR = 400;
export const DEFAULT_MONTHLY_LIMIT_CENTS = 2000;
// Per base: its name on the page, the hard time limit sent to the trainer as max_seconds (the run's
// highest cost is this at the rate above), and GPU seconds per take per epoch for the estimate
// (measured on Modal, fennec-trainer/docs/fine-tuning.md#training; large-v3 is turbo's encoder with
// four times the decoder, taken as twice turbo).
// And the languages each trains in, as fennec-trainer's models.BASES lists them: Whisper's tokenizer's,
// and the eight on Voxtral Mini's model card. The trainer refuses any other, so a list behind its own
// only means a clearer refusal there.
const WHISPER_LANGUAGES = (
  "en zh de es ru ko fr ja pt tr pl ca nl ar sv it id hi fi vi he uk el ms cs ro da hu ta no th ur hr bg lt la mi ml " +
  "cy sk te fa lv bn sr az sl kn et mk br eu is hy ne mn bs kk sq sw gl mr pa si km sn yo so af oc ka be tg sd gu am " +
  "yi lo uz fo ht ps tk nn mt sa lb my bo tl mg as tt haw ln ha ba jw su yue" +
  " nb jv" // the codes some catalogs use for Norwegian Bokmål and Javanese, which Whisper names no and jw
).split(" ");
export const BASE_INFO = {
  "whisper-large-v3-turbo": { label: "Whisper large-v3-turbo", maxSeconds: 2 * 3600, perTakeEpoch: 0.36, languages: WHISPER_LANGUAGES },
  "whisper-large-v3": { label: "Whisper large-v3", maxSeconds: 3 * 3600, perTakeEpoch: 0.72, languages: WHISPER_LANGUAGES },
  "voxtral-mini-3b": { label: "Voxtral Mini 3B", maxSeconds: 4 * 3600, perTakeEpoch: 0.8, languages: ["en", "es", "fr", "pt", "hi", "de", "nl", "it"] },
} as const;
export type Base = keyof typeof BASE_INFO;
export const BASES = Object.keys(BASE_INFO) as Base[];
export const isBase = (b: string): b is Base => b in BASE_INFO;
// Written without spaces between words: word error rate can't score them, so no model is trained in them.
const UNSPACED = ["ja", "zh", "th", "lo", "km", "my", "bo", "yue"];
/** A session's language without its region: "en" for "en-GB". */
export const languageCode = (language: string) => language.split("-")[0];
/** The bases that train in a session's language (its code, without a region): one model per language. */
export const basesFor = (language: string): Base[] => {
  const code = languageCode(language);
  return UNSPACED.includes(code) ? [] : BASES.filter((b) => (BASE_INFO[b].languages as readonly string[]).includes(code));
};
const SETUP_SECONDS = 300; // loading the base, scoring before and after, packaging
const EPOCHS = 5; // training stops after 2 epochs without improvement, at most 8

/** A run's likely GPU seconds on this many takes, and never more than its cap. */
export const estimateSeconds = (base: Base, takes: number) =>
  Math.min(BASE_INFO[base].maxSeconds, Math.round(SETUP_SECONDS + BASE_INFO[base].perTakeEpoch * takes * EPOCHS));

export const costCents = (gpuSeconds: number) => Math.ceil((gpuSeconds * GPU_CENTS_PER_HOUR) / 3600);
export const monthOf = (ms: number) => new Date(ms).toISOString().slice(0, 7);
export const iso = (ms: number) => new Date(ms).toISOString();

/** An error the API answers with `{error: {code, message}}` and `status`. Never carries take text. */
export type ApiErrorData = { code: string; message: string; status: number };
export const fail = (status: number, code: string, message: string): never => {
  throw new ConvexError<ApiErrorData>({ status, code, message });
};
export const notFound = (what = "session"): never => fail(404, "not_found", `no such ${what}`);

const hex = (bytes: ArrayBuffer | Uint8Array) =>
  [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");

export async function sha256Hex(data: string | ArrayBuffer | Uint8Array): Promise<string> {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : data;
  return hex(await crypto.subtle.digest("SHA-256", bytes as BufferSource));
}

/** A 256-bit random secret, base64url, with a readable prefix. */
export function newSecret(prefix: string): string {
  const b = crypto.getRandomValues(new Uint8Array(32));
  return prefix + btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export const newRunId = () => "run_" + hex(crypto.getRandomValues(new Uint8Array(12)));

/**
 * The user's current session: the open or finished one, else the newest one still being deleted, else null. A
 * user has at most one open or finished session (R5); a new one may open while an old one's deletion
 * finishes. A session whose manifest is still being stored (`importing`) is not there yet for any call.
 */
export async function currentSession(ctx: QueryCtx, userId: Id<"users">): Promise<Doc<"sessions"> | null> {
  const all = (
    await ctx.db
      .query("sessions")
      .withIndex("by_user", (q) => q.eq("userId", userId))
      .order("desc")
      .collect()
  ).filter((s) => !s.importing);
  return all.find((s) => s.state !== "deleting") ?? all.at(0) ?? null;
}

/** A session of this user that still takes the given kind of request. */
export async function ownSession(
  ctx: QueryCtx,
  userId: Id<"users">,
  allowed: readonly Doc<"sessions">["state"][],
): Promise<Doc<"sessions">> {
  const s = await currentSession(ctx, userId);
  if (!s) return notFound();
  if (!allowed.includes(s.state)) {
    return fail(409, s.state === "deleting" ? "deleting" : "finished", `the session is ${s.state}`);
  }
  return s;
}

/** A take by its app ID, only within this user's session. */
export async function ownTake(ctx: QueryCtx, session: Doc<"sessions">, appId: string): Promise<Doc<"takes">> {
  const t = await ctx.db
    .query("takes")
    .withIndex("by_session_app", (q) => q.eq("sessionId", session._id).eq("appId", appId))
    .unique();
  if (!t || t.userId !== session.userId) return notFound("take");
  return t;
}

export const audioKey = (t: Doc<"takes">) => `${t.userId}/${t.sessionId}/${t.appId}.wav`;
export const sessionPrefix = (s: Pick<Doc<"sessions">, "_id" | "userId">) => `${s.userId}/${s._id}/`;
