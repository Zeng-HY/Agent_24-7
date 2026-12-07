"""SMTP secrets stay in a private server environment file; never log messages."""
from email.message import EmailMessage
from email.utils import formataddr
import os
import smtplib
import ssl


class Mailer:
    def __init__(self, origin, site='cn'):
        self.origin=origin
        # cn: the Chinese mail as it has always been; global (海外站): from Teleply, the same mail with an English part first
        self.site=site
        self.host=os.environ.get('AR_SMTP_HOST','')
        self.user=os.environ.get('AR_SMTP_USER','')
        self.password=os.environ.get('AR_SMTP_PASSWORD','')
        self.sender=os.environ.get('AR_SMTP_FROM',self.user)
        self.port=int(os.environ.get('AR_SMTP_PORT','465'))
        self.verified=os.environ.get('AR_SMTP_VERIFIED')=='true'

    @property
    def ready(self):
        return bool(self.host and self.sender and self.user and self.password and self.verified)

    def compose(self, address, kind, code, pin=''):
        message=EmailMessage()
        message['From']=formataddr(('Teleply' if self.site=='global' else '遥应',self.sender));message['To']=address
        reset=kind=='reset'
        # the code first (typed on the page that asked for it), the link for another device; 30 minutes, once
        subject=(f'验证码 {pin} · ' if pin else '')+('重置密码' if reset else '验证邮箱')+' · 遥应'
        url=self.origin+'/account#'+('reset=' if reset else 'verify=')+code
        text=(f'验证码：{pin}\n\n' if pin else '')+('或打开链接：' if pin else '打开链接：')+url+'\n\n30 分钟内有效。不是你本人操作，忽略即可。'
        if self.site=='global':
            subject=(f'Verification code {pin} · ' if pin else '')+('Reset your password' if reset else 'Verify your email')+' · Teleply / '+subject
            text=((f'Verification code: {pin}\n\n' if pin else '')+('Or open this link: ' if pin else 'Open this link: ')+url
                  +'\n\nValid for 30 minutes. If you did not request this, you can ignore this email.\n\n----\n\n'+text)
        message['Subject']=subject
        message.set_content(text)
        return message

    def send(self, address, kind, code, pin=''):
        if not self.ready: raise ValueError('邮箱服务暂未启用')
        message=self.compose(address,kind,code,pin)
        try:
            if self.port==465:
                smtp=smtplib.SMTP_SSL(self.host,self.port,timeout=15,context=ssl.create_default_context())
            else:
                smtp=smtplib.SMTP(self.host,self.port,timeout=15)
                smtp.starttls(context=ssl.create_default_context())
            with smtp:
                smtp.login(self.user,self.password)
                smtp.send_message(message)
        except (OSError,smtplib.SMTPException):
            raise ValueError('邮件发送失败，请稍后重试') from None
