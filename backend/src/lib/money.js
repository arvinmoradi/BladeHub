import Decimal from 'decimal.js';
Decimal.set({ precision: 50 });

export function decimalValue(value, label = 'value') {
  let parsed;
  try { parsed = new Decimal(String(value)); } catch { throw new TypeError(`${label} must be a valid decimal.`); }
  if (!parsed.isFinite()) throw new TypeError(`${label} must be a valid decimal.`);
  return parsed;
}

export function convertUsdToToman(usdValue, rateValue) {
  const usd = decimalValue(usdValue, 'USD price');
  const rate = decimalValue(rateValue, 'Exchange rate');
  if (usd.lt(0) || rate.lte(0)) throw new RangeError('USD price must be non-negative and exchange rate must be positive.');
  return usd.mul(rate).toDecimalPlaces(0, Decimal.ROUND_HALF_UP).toFixed(0);
}
