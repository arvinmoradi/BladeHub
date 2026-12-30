export function productSearchVariants(value) {
  const compact = String(value || '').trim().replace(/\s+/gu, ' ').slice(0, 120);
  const variants = new Set([compact]);
  for (const current of [...variants]) {
    variants.add(current.replace(/[يى]/gu, 'ی').replace(/ك/gu, 'ک'));
    variants.add(current.replace(/ی/gu, 'ي').replace(/ک/gu, 'ك'));
  }
  return [...variants].filter(Boolean);
}
