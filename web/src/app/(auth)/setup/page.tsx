"use client";

import { useEffect, useState } from "react";

import { useRouter } from "next/navigation";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { api } from "@/lib/api";
import { auth } from "@/lib/auth";

export default function SetupPage() {
  const router = useRouter();
  const [password, setPassword] = useState("");
  const [confirm, setConfirm] = useState("");
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(false);
  const [checking, setChecking] = useState(true);
  // Ã¦Å¸Â¥Ã¤Â¸ÂÃ¥Ë†Â°Ã¥Ë†ÂÃ¥Â§â€¹Ã¥Å’â€“Ã§Å Â¶Ã¦â‚¬ÂÃ¦â€”Â¶Ã¤Â¸ÂÃ¨Æ’Â½Ã©Â»ËœÃ¨Â®Â¤Ã¥Â½â€œÃ¦Ë†Â"Ã¦Å“ÂªÃ¥Ë†ÂÃ¥Â§â€¹Ã¥Å’â€“"Ã¢â‚¬â€Ã¢â‚¬â€Ã©â€šÂ£Ã¦Â Â·Ã¤Â¼Å¡Ã¦Å Å Ã¥Ë†ÂÃ¥Â§â€¹Ã¥Å’â€“Ã¨Â¡Â¨Ã¥Ââ€¢Ã¦â€˜â€ Ã§Â»â„¢Ã¤Â¸â‚¬Ã¤Â¸Âª
  // Ã¥â€¦Â¶Ã¥Â®Å¾Ã¥Â·Â²Ã§Â»ÂÃ¨Â®Â¾Ã¨Â¿â€¡Ã¥Â¯â€ Ã§Â ÂÃ§Å¡â€žÃ¥Â®Å¾Ã¤Â¾â€¹Ã¯Â¼Å’Ã§â€Â¨Ã¦Ë†Â·Ã§â€¦Â§Ã§Ââ‚¬Ã¥Â¡Â«Ã¥Â°Â±Ã¤Â¼Å¡Ã¨Â¦â€ Ã§â€ºâ€“Ã¦Å½â€°Ã¥Å½Å¸Ã¥Â¯â€ Ã§Â ÂÃ£â‚¬â€šÃ¦Â­Â¤Ã¦â€”Â¶Ã¥â€¦Â³Ã©â€”Â­Ã¥â€¦Â¥Ã¥ÂÂ£Ã£â‚¬â€š
  const [unavailable, setUnavailable] = useState(false);

  useEffect(() => {
    api
      .authStatus()
      .then(({ initialized }) => {
        if (initialized) router.replace("/login");
      })
      .catch((err) => {
        setError(err instanceof Error ? err.message : "Unable to connect to the backend service");
        setUnavailable(true);
      })
      .finally(() => setChecking(false));
  }, [router]);

  async function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    if (password !== confirm) {
      setError("The passwords do not match");
      return;
    }
    if (password.length < 8) {
      setError("Password must be at least 8 characters");
      return;
    }
    setLoading(true);
    setError("");
    try {
      const { token } = await api.initPassword(password);
      auth.setToken(token);
      router.replace("/function/tasks");
    } catch (err) {
      setError(err instanceof Error ? err.message : "Initialization failed");
    } finally {
      setLoading(false);
    }
  }

  if (checking) return null;

  return (
    <div className="flex h-dvh">
      {/* Left panel */}
      <div className="hidden flex-col items-center justify-center bg-primary p-12 text-center lg:flex lg:w-1/3">
        <div className="relative flex items-center justify-center">
          <div className="absolute size-80 rounded-full border border-primary-foreground/10" />
          <div className="absolute size-60 rounded-full border border-primary-foreground/15" />
          <div className="absolute size-40 rounded-full border border-primary-foreground/20" />
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img src="/agent-logo.png" alt="MANTIS" width={160} height={160} className="relative brightness-0 invert" />
        </div>
      </div>

      {/* Right panel */}
      <div className="flex w-full items-center justify-center bg-background p-8 lg:w-2/3">
        <div className="w-full max-w-md space-y-10 py-24 lg:py-32">
          <div className="space-y-4 text-center">
            <h2 className="text-2xl font-medium tracking-tight">{unavailable ? "Unable to determine initialization status" : "Set Up Password"}</h2>
            <p className="mx-auto max-w-xl text-muted-foreground">
              {unavailable
                ? "The backend or database is temporarily unavailable. To avoid overwriting the existing password on this instance, the setup entry point has been temporarily disabledÃ¢â‚¬â€please restore the service and try again."
                : "Welcome to MANTIS. Please set a sign-in password for your account (at least 8 characters)."}
            </p>
          </div>
          {unavailable ? (
            <div className="flex flex-col gap-4">
              {error && <p className="text-center text-sm text-destructive">{error}</p>}
              <Button type="button" className="w-full" onClick={() => window.location.reload()}>
                Retry
              </Button>
            </div>
          ) : (
            <form onSubmit={handleSubmit} className="flex flex-col gap-4">
              <div className="space-y-1.5">
                <Label htmlFor="password">New password</Label>
                <Input
                  id="password"
                  type="password"
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  placeholder="At least 8 characters"
                  autoFocus
                  autoComplete="new-password"
                />
              </div>
              <div className="space-y-1.5">
                <Label htmlFor="confirm">Confirm password</Label>
                <Input
                  id="confirm"
                  type="password"
                  value={confirm}
                  onChange={(e) => setConfirm(e.target.value)}
                  placeholder="Re-enter password"
                  autoComplete="new-password"
                />
              </div>
              {error && <p className="text-sm text-destructive">{error}</p>}
              <Button type="submit" className="w-full" disabled={loading || !password || !confirm}>
                {loading ? "Saving..." : "Set Password and Sign In"}
              </Button>
            </form>
          )}
        </div>
      </div>
    </div>
  );
}
