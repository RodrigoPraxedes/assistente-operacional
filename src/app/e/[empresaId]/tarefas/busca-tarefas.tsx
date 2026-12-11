"use client";

import { useRouter } from "next/navigation";
import { useEffect, useRef, useTransition } from "react";
import { Input } from "@/components/ui";

// Campo de pesquisa que filtra enquanto digita (espera 300 ms de pausa) e mantém os outros filtros da URL.
export function BuscaTarefas({ inicial }: { inicial: string }) {
  const router = useRouter();
  const [, startTransition] = useTransition();
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);

  useEffect(() => () => clearTimeout(timer.current), []);

  function aoDigitar(valor: string) {
    clearTimeout(timer.current);
    timer.current = setTimeout(() => {
      const params = new URLSearchParams(window.location.search);
      params.delete("editada");
      if (valor.trim()) params.set("q", valor);
      else params.delete("q");
      const qs = params.toString();
      startTransition(() => router.replace(qs ? `?${qs}` : window.location.pathname, { scroll: false }));
    }, 300);
  }

  return (
    <Input
      type="search"
      name="q"
      defaultValue={inicial}
      onChange={(e) => aoDigitar(e.target.value)}
      placeholder="Pesquisar tarefas"
      aria-label="Pesquisar tarefas"
      className="!w-full !py-1.5 text-sm"
    />
  );
}
