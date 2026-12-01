// The synthetic gateway uses this numeric value as both its signed payload and transaction ID.
export function fakeSignedTransactionInfo(timestamp = Date.now(), suffix = Math.floor(Math.random() * 1_000_000)) {
  return String(timestamp).padStart(13, '0') + String(suffix).padStart(6, '0');
}
