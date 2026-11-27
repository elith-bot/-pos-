# -*- coding: utf-8 -*-
"""
نموذج Terminal يَسجِّل كل جهاز كاشير (terminal) يَتصل بالخادم الرئيسي.
يُستَخدم لتخزين معلومات الاتصال اللازمة لإرسال إشعارات المزامنة (push).

الحقول الأساسية:
- **id**            : معرف فريد (UUID) للجهاز.
- **group_id**      : معرف مجموعة المحل (يُستخرَج من TOPOLOGY) لتَأكيد أن الأجهزة تنتمي لنفس الفرع.
- **name**          : اسم الجهاز (مثال: "كاشير فرعي 1").
- **address**       : عنوان URL الذي يَستقبل طلبات HTTP من الخادم (مثال: "http://192.168.1.25:5000").
- **last_seen**     : طابع زمني لآخر تواصل، يُستَخدم لتنظيف الأجهزة غير النشطة.
- **is_active**     : علم يُحدَّد ما إذا كان الجهاز مسجَّلاً كقيد الاستخدام.
- **created_at**    : تاريخ إنشاء السجل.

يمكن توسيع النموذج لاحقاً ليشمل معلومات مثل نسخة البرنامج، نظام التشغيل، أو مفاتيح الترخيص.
"""

import uuid
from datetime import datetime
from flask_sqlalchemy import SQLAlchemy

# نفترض أن كائن db مُعرَّف في ملف models.py ويمكن استيراده من هناك
from .models import db


class Terminal(db.Model):
    __tablename__ = "terminals"

    # معرف فريد مُولَّد كـ UUID نصي لضمان عدم تكرار IDs عبر الشبكة
    id = db.Column(db.String(36), primary_key=True, default=lambda: str(uuid.uuid4()))
    # معرف مجموعة المحل لتجميع الأجهزة ضمن نفس البيئة
    group_id = db.Column(db.String(64), nullable=False, index=True)
    # اسم الجهاز لعرضه في لوحة الإدارة
    name = db.Column(db.String(120), nullable=False)
    # عنوان URL للجهاز (http://IP:PORT) حيث تستمع نقاط النهاية الخاصة بالمزامنة
    address = db.Column(db.String(256), nullable=False, unique=True)
    # آخر مرة تم فيها التواصل مع الجهاز – يُحدَّث عند كل طلب تسجيل أو إشعار
    last_seen = db.Column(db.DateTime, nullable=False, default=datetime.utcnow, onupdate=datetime.utcnow)
    # يحدد ما إذا كان الجهاز نشطاً (للتنظيف اليدوي أو الآلي للمتوقفين)
    is_active = db.Column(db.Boolean, default=True, nullable=False)
    # تاريخ إنشاء السجل
    created_at = db.Column(db.DateTime, default=datetime.utcnow, nullable=False)

    def to_dict(self):
        """تحويل السجل إلى قاموس JSON صَديق للواجهة الأمامية"""
        return {
            "id": self.id,
            "group_id": self.group_id,
            "name": self.name,
            "address": self.address,
            "last_seen": self.last_seen.isoformat() if self.last_seen else None,
            "is_active": self.is_active,
            "created_at": self.created_at.isoformat() if self.created_at else None,
        }

    def __repr__(self):
        return f"<Terminal {self.name} ({self.id})>"
