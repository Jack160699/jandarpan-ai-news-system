import type { Metadata } from "next";
import { BRAND } from "@/lib/brand";
import { buildUtilityPageMetadata } from "@/lib/seo/metadata";

export const metadata: Metadata = buildUtilityPageMetadata({
  title: `Reader Account · ${BRAND.nameEn}`,
  description:
    "जनदर्पण में साइन इन करें — Google से मुफ़्त खाता, या बिना लॉगिन पढ़ें।",
  path: "/login",
});

export default function LoginLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  return children;
}
