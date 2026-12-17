declare global {
  interface Window {
    __PAPYRUS_DEV_PAGE_CONFIG__?: object;
  }
}

export function getPageConfig<T>(): T {
  const config = window.__PAPYRUS_DEV_PAGE_CONFIG__;

  if (!config) {
    throw new Error("Missing Papyrus development page configuration");
  }

  return config as T;
}
