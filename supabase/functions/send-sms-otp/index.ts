const jsonHeaders = { "content-type": "application/json; charset=utf-8" };

function json(status: number, value: Record<string, unknown>): Response {
  return new Response(JSON.stringify(value), { status, headers: jsonHeaders });
}

function equalSecret(a: string, b: string): boolean {
  const encoder = new TextEncoder();
  const left = encoder.encode(a);
  const right = encoder.encode(b);
  let diff = left.length ^ right.length;
  const length = Math.max(left.length, right.length);
  for (let i = 0; i < length; i++) diff |= (left[i] ?? 0) ^ (right[i] ?? 0);
  return diff === 0;
}

function normalizePhilippineNumber(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const digits = value.replace(/\D/g, "");
  const normalized = digits.startsWith("63")
    ? digits
    : digits.startsWith("09")
    ? `63${digits.slice(1)}`
    : digits.startsWith("9")
    ? `63${digits}`
    : "";
  return /^639\d{9}$/.test(normalized) ? normalized : null;
}

function providerReason(item: Record<string, unknown>, number: string, apiToken: string): string | undefined {
  for (const key of ["error", "reason", "detail", "error_message"]) {
    const value = item[key];
    if (typeof value === "string" && value.trim()) {
      return value
        .replace(apiToken, "[redacted token]")
        .replace(number, "[redacted number]")
        .replace(/\b\d{6}\b/g, "[redacted code]")
        .slice(0, 180);
    }
  }
  return undefined;
}

function providerRecords(value: unknown): Record<string, unknown>[] {
  if (Array.isArray(value)) {
    return value.filter((item): item is Record<string, unknown> =>
      typeof item === "object" && item !== null && !Array.isArray(item)
    );
  }
  if (typeof value === "object" && value !== null) return [value as Record<string, unknown>];
  return [];
}

Deno.serve(async (request: Request): Promise<Response> => {
  if (request.method !== "POST") return json(405, { error: "POST is required." });

  const sharedSecret = Deno.env.get("SMS_EDGE_FUNCTION_SECRET") ?? "";
  const apiToken = Deno.env.get("SMS_API_TOKEN") ?? "";
  const senderName = Deno.env.get("SMS_SENDER_NAME") ?? "";
  const providerUrl = Deno.env.get("SMS_PROVIDER_URL") ?? "https://api.semaphore.co/api/v4/messages";
  let parsedProviderUrl: URL;
  try {
    parsedProviderUrl = new URL(providerUrl);
  } catch {
    return json(503, { error: "SMS_PROVIDER_URL is not a valid URL." });
  }
  if (
    parsedProviderUrl.protocol !== "https:" || parsedProviderUrl.hostname !== "api.semaphore.co" ||
    parsedProviderUrl.pathname !== "/api/v4/messages" || parsedProviderUrl.search || parsedProviderUrl.hash
  ) {
    return json(503, { error: "SMS_PROVIDER_URL must be Semaphore's HTTPS messages endpoint." });
  }
  if (!sharedSecret || !apiToken || !senderName) {
    return json(503, { error: "SMS Edge Function secrets are not configured." });
  }

  const supplied = request.headers.get("authorization")?.replace(/^Bearer\s+/i, "") ?? "";
  if (!equalSecret(supplied, sharedSecret)) return json(401, { error: "Unauthorized." });

  let payload: { to?: unknown; message?: unknown };
  try {
    payload = await request.json();
  } catch {
    return json(400, { error: "A valid JSON request is required." });
  }

  const number = normalizePhilippineNumber(payload.to);
  if (!number) return json(400, { error: "Enter a valid Philippine mobile number." });
  if (typeof payload.message !== "string" || payload.message.length < 1 || payload.message.length > 500) {
    return json(400, { error: "A valid SMS message is required." });
  }

  const body = new URLSearchParams({
    apikey: apiToken,
    number,
    message: payload.message,
    sendername: senderName,
  });

  let response: Response;
  let responseText: string;
  try {
    response = await fetch(parsedProviderUrl, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body,
    });
    responseText = await response.text();
  } catch {
    return json(502, { error: "Could not connect to Semaphore." });
  }

  let result: unknown;
  try {
    result = JSON.parse(responseText);
  } catch {
    return json(502, { error: `Semaphore returned HTTP ${response.status} with a non-JSON response.` });
  }

  const records = providerRecords(result);
  const item = records[0];
  const reason = item ? providerReason(item, number, apiToken) : undefined;
  if (!response.ok) {
    return json(502, { error: `Semaphore returned HTTP ${response.status}.${reason ? ` ${reason}` : ""}` });
  }

  if (!item) {
    return json(502, {
      error: `Semaphore returned HTTP ${response.status} without a message record. Check the API key, account balance, and active sender name.`,
    });
  }

  const status = typeof item.status === "string" ? item.status.trim() : "";
  if (["queued", "pending", "sent"].includes(status.toLowerCase())) {
    return json(200, { accepted: true });
  }

  const reasonText = status.toLowerCase() === "failed" || status.toLowerCase() === "refunded"
    ? "Check that the sender name is approved, the account has SMS credits, and the destination number is valid."
    : "Semaphore did not confirm that the message was queued.";
  return json(502, {
    error: `Semaphore rejected the SMS${status ? ` (status: ${status})` : " (missing status)"}.${reason ? ` ${reason}` : ` ${reasonText}`}`,
  });
});
