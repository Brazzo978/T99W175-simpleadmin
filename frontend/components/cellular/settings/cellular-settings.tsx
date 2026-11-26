"use client";

import { useState } from "react";
import Link from "next/link";
import type { TFunction } from "i18next";
import { useTranslation } from "react-i18next";
import { CardSimIcon } from "lucide-react";
import { toast } from "sonner";
import { PageShell } from "@/components/page-shell";
import { Button } from "@/components/ui/button";
import {
  Card,
  CardContent,
  CardDescription,
  CardFooter,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import { Checkbox } from "@/components/ui/checkbox";
import { Label } from "@/components/ui/label";
import { Skeleton } from "@/components/ui/skeleton";
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group";
import { useRadioSettings } from "@/hooks/use-radio-settings";
import { NETWORK_MODE_BITS, NR5G_MODE_LABELS, type Nr5gMode } from "@/lib/radio-at";

// Radio settings only. What depends on the SIM -- the active slot, the APN
// and the TTL -- lives on the SIM & APN page (components/cellular/sim-profiles),
// where a profile per SIM is the one place they are set.

const RAT_OPTIONS = [
  { key: "threeG", label: "3G" },
  { key: "fourG", label: "4G" },
  { key: "fiveG", label: "5G" },
] as const;

/** describeNetworkMode() of lib/radio-at.ts, in the current language. */
function networkModeText(t: TFunction, value: number | null): string {
  if (value === null) return t("network_mode.unknown");
  if (value === 0) return t("network_mode.automatic");
  const parts = [
    value & 1 ? "3G" : "",
    value & 2 ? "4G" : "",
    value & 4 ? "5G" : "",
  ].filter(Boolean);
  return parts.length ? parts.join(" + ") : t("network_mode.unknown");
}

export default function CellularSettingsComponent() {
  const { t } = useTranslation("cellular");
  const radio = useRadioSettings();
  const { data, isLoading, isBusy } = radio;

  // Local edit; null means "as on the modem".
  const [modeBits, setModeBits] = useState<number | null>(null);

  const currentMode = data?.networkMode ?? null;
  const shownBits = modeBits ?? (currentMode === 0 ? 7 : currentMode ?? 0);

  const saveMode = async (value: number) => {
    const result = await radio.setNetworkMode(value);
    if (result.ok) {
      toast.success(t("network_mode.toast_set", { mode: networkModeText(t, value) }));
      setModeBits(null);
    } else toast.error(result.message);
  };

  const saveNr5g = async (value: string) => {
    if (!value) return;
    const mode = Number(value) as Nr5gMode;
    const result = await radio.setNr5gMode(mode);
    if (result.ok) toast.success(t("nr5g_mode.toast_set", { mode: t(`nr5g_mode.options.${mode}`) }));
    else toast.error(result.message);
  };

  return (
    <PageShell
      title={t("page.title")}
      description={t("page.description")}
    >
      <Card>
        <CardHeader>
          <CardTitle>{t("network_mode.title")}</CardTitle>
          <CardDescription>
            {t("network_mode.description", {
              mode: isLoading ? "…" : networkModeText(t, currentMode),
            })}
          </CardDescription>
        </CardHeader>
        <CardContent className="grid gap-4">
          {isLoading ? (
            <Skeleton className="h-6 w-48" />
          ) : (
            <div className="flex flex-wrap gap-6">
              {RAT_OPTIONS.map((rat) => {
                const bit = NETWORK_MODE_BITS[rat.key];
                return (
                  <div key={rat.key} className="flex items-center gap-2">
                    <Checkbox
                      id={`rat-${rat.key}`}
                      checked={(shownBits & bit) !== 0}
                      disabled={isBusy}
                      onCheckedChange={(checked) =>
                        setModeBits((checked ? shownBits | bit : shownBits & ~bit) || 0)
                      }
                    />
                    <Label htmlFor={`rat-${rat.key}`}>{rat.label}</Label>
                  </div>
                );
              })}
            </div>
          )}
        </CardContent>
        <CardFooter className="flex flex-wrap gap-2">
          <Button
            onClick={() => saveMode(shownBits)}
            disabled={isBusy || isLoading || shownBits === 0 || modeBits === null}
          >
            {t("common:actions.apply")}
          </Button>
          <Button
            variant="outline"
            onClick={() => saveMode(0)}
            disabled={isBusy || isLoading || currentMode === 0}
          >
            {t("network_mode.automatic")}
          </Button>
        </CardFooter>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle>{t("nr5g_mode.title")}</CardTitle>
          <CardDescription>{t("nr5g_mode.description")}</CardDescription>
        </CardHeader>
        <CardContent>
          {isLoading ? (
            <Skeleton className="h-9 w-64" />
          ) : (
            <ToggleGroup
              type="single"
              variant="outline"
              value={data?.nr5gMode != null ? String(data.nr5gMode) : ""}
              onValueChange={saveNr5g}
              disabled={isBusy}
            >
              {(Object.keys(NR5G_MODE_LABELS) as unknown as Nr5gMode[]).map((mode) => (
                <ToggleGroupItem key={mode} value={String(mode)} className="px-4">
                  {t(`nr5g_mode.options.${mode}`)}
                </ToggleGroupItem>
              ))}
            </ToggleGroup>
          )}
        </CardContent>
      </Card>

      <Card className="@3xl/main:col-span-2">
        <CardHeader>
          <CardTitle>{t("sim_link.title")}</CardTitle>
          <CardDescription>{t("sim_link.description")}</CardDescription>
        </CardHeader>
        <CardFooter>
          <Button variant="outline" asChild>
            <Link href="/cellular/sim-profiles">
              <CardSimIcon />
              {t("sim_link.open")}
            </Link>
          </Button>
        </CardFooter>
      </Card>
    </PageShell>
  );
}
