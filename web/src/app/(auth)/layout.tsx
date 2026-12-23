import type { Metadata } from "next";
import type { ReactNode } from "react";

export const metadata: Metadata = {
  title: "Sign in",
};

export default function AuthLayout({ children }: { readonly children: ReactNode }) {
  return <>{children}</>;
}
