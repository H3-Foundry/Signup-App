import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  /* config options here */
  cacheComponents: true,
  partialPrefetching: true,
  // /account was the step 1 "signed in as" page; it became /profile.
  async redirects() {
    return [
      { source: "/account", destination: "/profile", permanent: false },
      // The admin Roles page became Users (2026-12-22).
      { source: "/manage/roles", destination: "/manage/users", permanent: false },
    ];
  },
};

export default nextConfig;
