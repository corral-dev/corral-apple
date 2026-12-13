import { LegalDocument, support } from './legal'

const license = 'https://www.apple.com/legal/internet-services/itunes/dev/stdeula/'
const subscriptions = 'https://support.apple.com/118428'
const refunds = 'https://reportaproblem.apple.com/'

export function Terms() {
  return <LegalDocument en={{
    title: 'Corral Terms of Use',
    sections: [
      ['What these terms cover',
        <>These terms describe the official Corral apps and related services, including Corral Pro. Corral lets you work with AI assistants and terminals on a computer you pair. For questions or help, contact the Corral team at {support}.</>,
        <>For App Store copies, <a href={license}>Apple’s standard license agreement</a> governs the software license unless a separate license is provided. These service terms do not replace that license. Open-source components remain subject to their own licenses.</>],
      ['Remote access can change your computer',
        'Only connect to devices, accounts and repositories you are authorized to use. Pairing can grant control with the permissions of the host user. Keep pairing codes and credentials private. If a device is lost or a code exposed, revoke access on the host and review recent activity.',
        'Commands and automated tasks can overwrite files, deploy changes or incur third-party charges. Confirm the computer, project and session before sending instructions. Keep backups and require confirmation for sensitive actions. Closing Corral or losing the connection may leave tasks running. Check the host before retrying.'],
      ['AI tools and your content',
        'AI responses and voice transcripts can be wrong. Review generated code, dictated commands and proposed changes before using them. Your chosen assistants run under their own settings and service terms. Corral Pro does not include separate subscriptions or usage fees charged by those providers.',
        <>You keep your rights to the material you provide. Share only what you have permission to process. Do not use Corral for unauthorized access, to bypass access controls or to disrupt other people’s systems. See our <a href="/privacy/">Privacy Notice</a> for what goes to the host, voice service and other providers.</>],
      ['Corral Pro and renewals',
        'Review the included features, applicable usage limits, price and billing period before buying. The App Store confirmation shows the amount charged to your Apple Account. Monthly and annual subscriptions renew for the selected period unless canceled at least 24 hours before the current period ends. Apple may charge for renewal during those final 24 hours.',
        <>On iPhone, open Settings, tap your name, then Subscriptions and Corral. On Mac, use the <a href={subscriptions}>Apple subscription settings</a>. After cancellation, paid access generally continues through the paid period. Signing out, deleting Corral data or uninstalling the app does not cancel an Apple subscription.</>],
      ['Restoring access, codes and refunds',
        <>Use Restore Purchases with the Apple Account used to buy the subscription. You may need to sign in to Corral to sync access. Redemption codes follow the eligibility and validity rules shown with the offer. For App Store refunds, <a href={refunds}>send a request to Apple</a>. If a purchase is missing or a code fails, contact {support}. Your statutory rights still apply.</>],
      ['Interruptions and responsibility',
        'Availability depends on your computer, network, relay and third-party services. If a connection fails, check whether the command ran before sending it again. If a paid feature becomes unavailable, contact us so we can investigate and discuss available remedies.',
        'Responsibility for loss depends on the cause and applicable law. Nothing in these terms excludes liability that cannot legally be excluded or limits mandatory consumer rights.'],
      ['Updates and disputes',
        <>We publish revisions on this page and will give additional notice or seek agreement when required. If you dispute a charge or service decision, contact {support} with the date and a description. Do not send passwords or pairing codes. You may also use the consumer protection authorities or courts available to you under applicable law.</>],
    ],
  }} zh={{
    title: 'Corral 使用条款',
    sections: [
      ['适用范围',
        <>本条款适用于 Corral 官方客户端和相关服务，包括 Corral Pro。你可以通过 Corral 使用配对电脑上的 AI 助手和终端。如有疑问或需要帮助，请通过 {support} 联系 Corral 团队。</>,
        <>通过 App Store 下载的版本，除另有许可协议外，软件许可适用 <a href={license}>Apple 标准许可协议</a>。本服务条款不取代该协议。开源组件仍适用各自的许可证。</>],
      ['远程操作会影响电脑上的内容',
        '请只连接你有权使用的设备、账号和代码仓库。配对后，远程设备可以在电脑当前用户的权限范围内执行操作。请妥善保管配对码和登录凭据。设备遗失或配对码泄露时，请在电脑上撤销授权并检查近期操作。',
        '命令和自动化任务可能覆盖文件、部署变更或产生第三方费用。发送指令前，请核对电脑、项目和会话。建议提前备份重要数据，并为敏感操作开启确认。关闭 Corral 或断开连接后，任务仍可能继续运行。重试前请先查看电脑上的执行结果。'],
      ['AI 工具和你的内容',
        'AI 回答和语音转写可能有误。使用前请检查生成的代码、听写的命令和建议的改动。你选择的助手遵循各自的配置和服务条款。Corral Pro 不包含这些服务商另行收取的订阅费或用量费。',
        <>你保留对所提供内容享有的权利。请只发送你有权处理的资料。不得使用 Corral 未经授权访问设备、绕过访问控制或干扰他人系统。有关配对电脑、语音服务和其他服务商分别会收到哪些信息，请参阅<a href="/privacy/#zh-hans">隐私政策</a>。</>],
      ['Corral Pro 和自动续费',
        '购买前，请核对所含功能、用量限制、价格和计费周期。Apple 账户的扣款金额以 App Store 确认页面为准。连续包月或包年订阅会按所选周期自动续费。如不想续订，请至少在当前周期结束前 24 小时取消。Apple 可能在到期前的最后 24 小时内扣取续费款项。',
        <>在 iPhone 上，打开“设置”，轻点你的姓名，进入“订阅”并选择 Corral。在 Mac 上，请按 <a href={subscriptions}>Apple 的订阅管理指引</a>操作。取消后，通常仍可使用至已付费周期结束。退出登录、清除 Corral 数据或卸载应用均不会取消 Apple 订阅。</>],
      ['恢复购买、兑换码和退款',
        <>请使用购买时的 Apple 账户选择“恢复购买”。同步权益时可能还需登录 Corral。兑换码的适用条件和有效期以领取时的说明为准。如需退还 App Store 购买款项，可<a href={refunds}>向 Apple 申请退款</a>。如购买后权益未到账或兑换失败，请联系 {support}。你依法享有的权利不受影响。</>],
      ['服务中断与责任',
        '服务能否正常使用取决于配对电脑、网络、中继和第三方服务。连接中断时，请先确认命令是否已执行，再决定是否重发。如付费功能无法使用，请联系我们排查并协商处理。',
        '发生损失时，各方根据实际原因和适用法律承担相应责任。本条款不排除依法不得免除的责任，也不限制消费者依法享有的权利。'],
      ['条款更新与争议处理',
        <>条款更新会在本页公布。依法需要另行通知或征得同意时，我们会相应办理。如对扣款或服务处理结果有异议，请将发生日期和情况说明发送至 {support}，切勿附上密码或配对码。你也可以依法向消费者权益保护部门投诉，或向有管辖权的法院提起诉讼。</>],
    ],
  }} />
}
