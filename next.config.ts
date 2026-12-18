import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  /* config options here */
  cacheComponents: true,
  partialPrefetching: true,
  // /account was the step 1 "signed in as" page; it became /profile.
  async redirects() {
    return [{ source: "/account", destination: "/profile", permanent: false }];
  },
};

export default nextConfig;
