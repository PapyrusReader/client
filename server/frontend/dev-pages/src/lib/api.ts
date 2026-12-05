interface ApiOptions {
  accessToken: string | null;
  onResponse: (result: { status: number; body: unknown }) => void;
}

export async function callApi<T>(url: string, request: RequestInit, options: ApiOptions) {
  const headers = new Headers(request.headers);

  if (typeof request.body === "string" && !headers.has("Content-Type")) {
    headers.set("Content-Type", "application/json");
  }

  if (options.accessToken) {
    headers.set("Authorization", `Bearer ${options.accessToken}`);
  }

  const response = await fetch(url, { ...request, headers, mode: "same-origin" });
  const text = await response.text();
  let body: T | string | null = null;

  if (text) {
    try {
      body = JSON.parse(text) as T;
    } catch {
      body = text;
    }
  }

  options.onResponse({ status: response.status, body });
  return { response, body };
}
