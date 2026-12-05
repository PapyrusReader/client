export function loadStoredState<T extends object>(key: string): Partial<T> {
  try {
    const stored = JSON.parse(localStorage.getItem(key) ?? "null");
    return stored !== null && typeof stored === "object" && !Array.isArray(stored) ? stored : {};
  } catch {
    return {};
  }
}

export function saveStoredState(key: string, state: object): void {
  localStorage.setItem(key, JSON.stringify(state));
}
