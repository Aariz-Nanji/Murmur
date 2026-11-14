import type { NextConfig } from 'next'

const config: NextConfig = {
  // `pg` is a native Node driver and must not be bundled into the server build.
  serverExternalPackages: ['pg'],
}

export default config
