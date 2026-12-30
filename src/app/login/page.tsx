import { SignInPage } from "@/features/reader-ds/experience";

type LoginPageProps = {
  searchParams: Promise<{ authError?: string | string[] }>;
};

/** Optional reader sign-in. Reading never requires an account. */
export default async function LoginPage({ searchParams }: LoginPageProps) {
  const { authError } = await searchParams;
  return <SignInPage authError={typeof authError === "string" ? authError : null} />;
}
