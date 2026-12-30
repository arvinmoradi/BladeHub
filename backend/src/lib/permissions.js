export function hasPermission(user, permission) {
  return Boolean(user?.isOwner || user?.permissions?.has(permission));
}
