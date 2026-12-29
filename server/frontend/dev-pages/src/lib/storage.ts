/** Remove credentials saved by previous builds, including other PowerSync client names. */
export function clearLegacySessions(): void {
  try {
    localStorage.removeItem("papyrus-auth-sandbox-state");

    for (let index = localStorage.length - 1; index >= 0; index--) {
      const key = localStorage.key(index);

      if (key?.startsWith("papyrus-powersync-sandbox:")) {
        localStorage.removeItem(key);
      }
    }
  } catch {
    // The sandbox also works when the browser blocks storage.
  }
}
