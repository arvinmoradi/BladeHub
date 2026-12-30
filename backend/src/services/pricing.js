import { AppError } from '../lib/errors.js';
import { db } from '../db.js';
import Decimal from 'decimal.js';
import { convertUsdToToman, decimalValue } from '../lib/money.js';

export async function currentRate() {
  const rate = await db.exchangeRate.findFirst({ where: { isCurrent: true }, orderBy: { fetchedAt: 'desc' } });
  if (!rate) return null;
  const isStale = rate.status === 'LIVE' && Date.now() - rate.fetchedAt.getTime() > Number(process.env.USD_CACHE_TTL_MINUTES || 30) * 60_000;
  return { id: rate.id, rate: rate.rate.toString(), baseCurrency: rate.baseCurrency, quoteCurrency: rate.quoteCurrency, source: rate.source, status: isStale ? 'cached' : rate.status.toLowerCase(), fetchedAt: rate.fetchedAt };
}

export async function setManualRate(value, actorId) {
  let rate;
  try { rate = decimalValue(value, 'Rate'); } catch { throw new AppError(400, 'INVALID_RATE', 'Enter a valid USD to Toman rate.'); }
  if (!rate.isFinite() || rate.lte(0) || rate.gt('1000000000')) throw new AppError(400, 'INVALID_RATE', 'Enter a valid USD to Toman rate.');
  return db.$transaction(async tx => {
    await tx.exchangeRate.updateMany({ where: { isCurrent: true }, data: { isCurrent: false } });
    const record = await tx.exchangeRate.create({ data: { rate: rate.toFixed(4), source: 'owner-manual', status: 'MANUAL', isCurrent: true } });
    await tx.auditLog.create({ data: { actorId, action: 'exchange_rate.manual_override', entityType: 'exchange_rate', entityId: record.id, metadata: { rate: rate.toFixed(4), unit: 'TOMAN' } } });
    return record;
  });
}

export async function refreshRate() {
  // External adapters must explicitly declare Toman. No implicit Rial conversion is accepted.
  const provider = process.env.USD_PROVIDER || 'manual';
  const url = process.env.USD_PROVIDER_URL;
  if (!url || provider === 'manual') return { rate: await currentRate(), refreshed: false, reason: 'No external provider is configured.' };
  const prior = await currentRate();
  if (prior?.status === 'manual') return { rate: prior, refreshed: false, reason: 'Manual override is active.' };
  let response, payload;
  try {
    response = await fetch(url, { signal: AbortSignal.timeout(7000), headers: process.env.USD_PROVIDER_API_KEY ? { authorization: `Bearer ${process.env.USD_PROVIDER_API_KEY}` } : {} });
    if (!response.ok) throw new Error('Provider returned a non-success response.');
    payload = await response.json();
  } catch {
    const cached = await currentRate();
    if (cached) return { rate: { ...cached, status: 'cached' }, refreshed: false, reason: 'Provider unavailable; showing the last valid rate.' };
    throw new AppError(502, 'RATE_PROVIDER_ERROR', 'The exchange rate provider failed and no cached rate exists.');
  }
  let parsedRate;
  try { parsedRate = new Decimal(String(payload.rate)); } catch { parsedRate = new Decimal(0); }
  if (payload.quoteCurrency !== 'TOMAN' || !parsedRate.isFinite() || parsedRate.lte(0) || parsedRate.gt('1000000000')) {
    if (prior) return { rate: { ...prior, status: 'cached' }, refreshed: false, reason: 'Provider response was invalid; showing the last valid rate.' };
    throw new AppError(502, 'RATE_PROVIDER_INVALID', 'Provider response must include a positive rate with quoteCurrency TOMAN.');
  }
  const rate = parsedRate.toFixed(4);
  await db.$transaction(async tx => {
    await tx.exchangeRate.updateMany({ where: { isCurrent: true }, data: { isCurrent: false } });
    await tx.exchangeRate.create({ data: { rate, source: provider, status: 'LIVE', isCurrent: true } });
  });
  return { rate: await currentRate(), refreshed: true };
}

export async function priceData(input) {
  if (input.pricingMode === 'TOMAN') {
    let toman;
    try { toman = decimalValue(input.priceToman, 'Toman price'); } catch { throw new AppError(400, 'INVALID_PRICE', 'Toman price must be zero or greater.'); }
    if (!toman.isFinite() || toman.lt(0) || toman.gt('99999999999999999999')) throw new AppError(400, 'INVALID_PRICE', 'Toman price must be zero or greater.');
    return { priceToman: toman.toDecimalPlaces(0, Decimal.ROUND_HALF_UP).toFixed(0), priceUsd: null, appliedRate: null, rateUpdatedAt: null };
  }
  if (input.priceUsd == null) throw new AppError(400, 'INVALID_PRICE', 'USD price must be zero or greater.');
  const rate = await currentRate();
  if (!rate) throw new AppError(409, 'RATE_UNAVAILABLE', 'Set or refresh the USD to Toman rate before saving a USD priced product.');
  let usd;
  try { usd = decimalValue(input.priceUsd, 'USD price'); } catch { throw new AppError(400, 'INVALID_PRICE', 'Enter a valid USD price.'); }
  if (!usd.isFinite() || usd.lt(0) || usd.gt('999999999999.99')) throw new AppError(400, 'INVALID_PRICE', 'Enter a valid USD price.');
  const toman = convertUsdToToman(usd.toFixed(2), rate.rate);
  return { priceUsd: usd.toFixed(2), priceToman: toman, appliedRate: rate.rate, rateUpdatedAt: rate.fetchedAt };
}
