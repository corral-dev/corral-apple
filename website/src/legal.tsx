import type { ReactNode } from 'react'

type Section = [title: string, ...paragraphs: ReactNode[]]
type Document = { title: string; sections: Section[] }

export const support = <a href="mailto:support@caozc.com">support@caozc.com</a>

export function LegalDocument({ en, zh }: { en: Document; zh: Document }) {
  return (
    <article className="mx-auto max-w-3xl px-5 py-12 sm:px-8 sm:py-16 [&_a]:text-foreground [&_a]:underline [&_a]:underline-offset-4">
      {([['en', en], ['zh-hans', zh]] as const).map(([id, doc]) => {
        const chinese = id === 'zh-hans'
        const Title = chinese ? 'h2' : 'h1'
        const Heading = chinese ? 'h3' : 'h2'
        return (
          <section
            key={id}
            id={id}
            ref={node => {
              if (node && window.location.hash === '#' + id) node.scrollIntoView()
            }}
            lang={chinese ? 'zh-Hans' : 'en'}
            className="last:mt-12 last:border-t last:border-border last:pt-8"
          >
            <Title className="text-4xl font-semibold tracking-tight">{doc.title}</Title>
            <div className="mt-4 flex flex-wrap gap-x-4 gap-y-2 text-sm text-muted-foreground">
              {chinese ? <a href="#en" lang="en">English</a> : <a href="#zh-hans" lang="zh-Hans">简体中文</a>}
              <time dateTime="2026-12-12">{chinese ? '更新于 2026 年 12 月 12 日' : 'Updated December 12, 2026'}</time>
            </div>
            <div className="mt-8 space-y-7 leading-relaxed text-muted-foreground">
              {doc.sections.map(([title, ...paragraphs]) => (
                <section key={title} className="space-y-2">
                  <Heading className="text-xl font-semibold text-foreground">{title}</Heading>
                  {paragraphs.map((paragraph, i) => <p key={i}>{paragraph}</p>)}
                </section>
              ))}
            </div>
          </section>
        )
      })}
    </article>
  )
}
