export function decodeJwt(token: string | undefined): unknown {
  const payload = token?.split(".")[1];

  if (!payload) {
    return null;
  }

  try {
    const binary = atob(payload.replaceAll("-", "+").replaceAll("_", "/"));
    const bytes = Uint8Array.from(binary, (char) => char.charCodeAt(0));
    return JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    return null;
  }
}
