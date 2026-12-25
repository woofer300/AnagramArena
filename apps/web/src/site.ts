// These public values are baked into static HTML. There is no runtime API.
export const storeURL = import.meta.env.PUBLIC_APP_STORE_URL?.trim() || undefined;
export const supportEmail = import.meta.env.PUBLIC_SUPPORT_EMAIL?.trim() || undefined;

if (storeURL && !/^https:\/\/apps\.apple\.com\/.*\/id\d+/.test(storeURL)) {
  throw new Error("PUBLIC_APP_STORE_URL must point to the iOS listing on apps.apple.com.");
}
if (supportEmail && !/^[\w.+-]+@[\w.-]+\.[a-z]+$/i.test(supportEmail)) {
  throw new Error("Provide a valid PUBLIC_SUPPORT_EMAIL or leave it unset.");
}
