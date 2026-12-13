import { Button } from '@x0c/ui'
import type { ReactNode } from 'react'
import corralIcon from './assets/corral.png'
import { Terms } from './terms'
import { Privacy } from './privacy'

const releaseURL = 'https://github.com/corral-dev/corral-apple/releases/latest'
const sourceURL = 'https://github.com/corral-dev'

function SiteLink({ href, children }: { href: string; children: ReactNode }) {
  return <a className="rounded-sm text-muted-foreground hover:text-foreground focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-ring" href={href}>{children}</a>
}

export function CorralSite({ page }: { page: string }) {
  return (
    <div className="flex min-h-dvh flex-col bg-background text-foreground">
      <header className="border-b border-border">
        <div className="mx-auto flex min-h-16 max-w-5xl flex-wrap items-center justify-between gap-3 px-5 py-3 sm:px-8">
          <a href="/" className="flex items-center gap-2.5 text-base font-semibold tracking-tight">
            <img src={corralIcon} width="28" height="28" alt="" /> Corral
          </a>
          <nav aria-label="Primary" className="flex items-center gap-4 text-sm sm:gap-6">
            <SiteLink href="/terms/">Terms</SiteLink>
            <a className={page === 'privacy' ? 'font-semibold' : 'text-muted-foreground hover:text-foreground'} href="/privacy/" aria-current={page === 'privacy' ? 'page' : undefined}>Privacy</a>
            <SiteLink href={sourceURL}>GitHub</SiteLink>
          </nav>
        </div>
      </header>

      <main className="grow">
        {page === 'terms' ? <Terms /> : page === 'privacy' ? <Privacy /> : (
          <div className="mx-auto max-w-5xl px-5 sm:px-8">
            <section className="mx-auto flex max-w-3xl flex-col items-center py-16 text-center sm:py-24">
              <img src={corralIcon} width="92" height="92" alt="" className="mb-7" />
              <h1 className="text-4xl font-semibold tracking-tight text-balance sm:text-6xl">Your coding agents, together.</h1>
              <p className="mt-5 max-w-xl text-lg leading-relaxed text-pretty text-muted-foreground">Follow Claude Code, Codex, OpenCode, Cursor, Pi, and Antigravity from one native Mac app. Switch between chat and terminal while your agents run on the computer you pair with.</p>
              <div className="mt-8 flex flex-wrap items-center justify-center gap-3">
                <Button asChild size="lg"><a href={releaseURL}>Download for Mac</a></Button>
                <Button asChild size="lg" variant="outline"><a href={sourceURL}>View on GitHub</a></Button>
              </div>
              <p className="mt-4 text-xs text-muted-foreground">macOS 26 or later · Signed and notarized</p>
            </section>
            <section lang="zh-Hans" className="mx-auto max-w-3xl border-t border-border pt-10 pb-14 text-center sm:pb-20" aria-labelledby="corral-zh">
              <h2 id="corral-zh" className="text-2xl font-semibold tracking-tight">在 Mac 上管理你的编程助手</h2>
              <p className="mx-auto mt-3 max-w-xl leading-relaxed text-pretty text-muted-foreground">在一个窗口里查看不同助手的进展，随时切换聊天和终端。助手照常运行在你配对的电脑上。</p>
              <p className="mt-5 text-sm"><a href={releaseURL} className="underline underline-offset-4">下载 Mac 版</a></p>
            </section>
          </div>
        )}
      </main>

      <footer className="border-t border-border">
        <div className="mx-auto flex max-w-5xl flex-wrap items-center justify-between gap-4 px-5 py-6 text-sm sm:px-8">
          <span className="font-medium">Corral</span>
          <nav aria-label="Footer" className="flex flex-wrap gap-x-5 gap-y-2">
            <SiteLink href="/terms/">Terms · 使用条款</SiteLink>
            <SiteLink href="/privacy/">Privacy · 隐私说明</SiteLink>
            <SiteLink href="mailto:support@caozc.com">Support</SiteLink>
          </nav>
        </div>
      </footer>
    </div>
  )
}
