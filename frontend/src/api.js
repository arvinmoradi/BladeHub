export async function api(path, options = {}) {
  const response = await fetch(`/api/v1${path}`, { credentials: 'include', ...options, headers: { ...(options.body ? { 'Content-Type': 'application/json' } : {}), ...options.headers } });
  const payload = await response.json().catch(() => ({}));
  if (!response.ok) { const error = new Error(payload?.error?.message || 'Request failed'); error.status = response.status; throw error; }
  return payload.data;
}
