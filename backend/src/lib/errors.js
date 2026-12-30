export class AppError extends Error {
  constructor(status, code, message, details) {
    super(message); this.status = status; this.code = code; this.details = details;
  }
}
export const asyncRoute = fn => (req, res, next) => Promise.resolve(fn(req, res, next)).catch(next);
export function errorHandler(error, req, res, next) {
  if (res.headersSent) return next(error);
  if (error?.name === 'MulterError') return res.status(error.code === 'LIMIT_FILE_SIZE' ? 413 : 400).json({ ok: false, error: { code: 'UPLOAD_INVALID', message: error.code === 'LIMIT_FILE_SIZE' ? 'Uploaded file exceeds the configured size limit.' : 'Uploaded file was rejected.' } });
  if (error?.code === 'P2002') return res.status(409).json({ ok: false, error: { code: 'DUPLICATE_VALUE', message: 'A record with this value already exists.' } });
  if (error?.code === 'P2025') return res.status(404).json({ ok: false, error: { code: 'NOT_FOUND', message: 'The requested record was not found.' } });
  const status = error instanceof AppError ? error.status : 500;
  if (status >= 500) console.error(error);
  res.status(status).json({ ok: false, error: { code: error.code || 'INTERNAL_ERROR', message: status >= 500 ? 'An unexpected error occurred.' : error.message, ...(error.details ? { details: error.details } : {}) } });
}
