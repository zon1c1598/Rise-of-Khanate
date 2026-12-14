// Pure retry decisions. The caller owns durable storage and keeps the same body and key.
export function afterDelivery(item, {status = 0, retryAfterSeconds = 0}, now) {
  if (status >= 200 && status < 300) return {state:"delivered",id:item.id};
  if (![0,408,429,502,503,504].includes(status)) return {...item,state:"review",status};
  const attempts = item.attempts + 1;
  const wait = Math.max(1000 * 2 ** Math.min(attempts,8),1000 * retryAfterSeconds);
  return {...item,state:"retry",attempts,nextAt:now+wait};
}
