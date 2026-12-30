#!/bin/sh
set -eu

if [ -d prisma/migrations ] && find prisma/migrations -mindepth 1 -maxdepth 1 -type d -print -quit | grep -q .; then
  npx prisma migrate deploy
else
  npx prisma db push
fi
