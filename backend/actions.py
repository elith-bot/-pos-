from core_system import core
from models import db, Table, ActiveOrder, ActiveOrderItem, Product

@core.action(name="get_tables", description="يجلب جميع الطاولات مع أسعار طلباتها النشطة")
def get_tables():
    from timed_games import GameSession, GameTable, PENDING_GAME_STATES
    linked = {table_id for table_id, in db.session.query(GameSession.table_id).filter(
        GameSession.table_id.is_not(None), GameSession.state.in_(PENDING_GAME_STATES)).distinct()}
    tables = (db.session.query(Table, GameTable.station_id).outerjoin(GameTable)
              .order_by(Table.table_number.asc()).all())
    result = []
    for t, station_id in tables:
        total_price = 0.0
        if t.is_active:
            order = ActiveOrder.query.filter_by(table_id=t.id).first()
            if order:
                total_price = order.total_amount
        result.append({
            'id': t.id,
            'table_number': t.table_number,
            'name': t.name or f"طاولة {t.table_number}",
            'game_station_id': station_id,
            'is_active': t.is_active or t.id in linked,
            'total_price': total_price
        })
    return result

@core.action(name="create_tables", description="يضيف مجموعة من الطاولات الجديدة للمطعم")
def create_tables(count: int):
    last_number = db.session.query(db.func.max(Table.table_number)).filter(Table.table_number > 0).scalar() or 0
    new_tables = []
    for i in range(count):
        t_num = last_number + i + 1
        new_table = Table(table_number=t_num, name=f"طاولة {t_num}")
        db.session.add(new_table)
        new_tables.append(new_table)
    db.session.commit()
    return {"status": "success", "added": count}

@core.action(name="clear_all_tables", description="يحذف طاولات المطعم وطلباتها النشطة (للتهيئة)")
def clear_all_tables():
    from timed_games import GameSession, PENDING_GAME_STATES
    dining_ids = db.select(Table.id).where(Table.table_number >= 0)
    if GameSession.query.filter(GameSession.table_id.in_(dining_ids),
                                GameSession.state.in_(PENDING_GAME_STATES)).first():
        return {"status": "error", "message": "سدّد جلسات اللعب المرتبطة قبل حذف الطاولات."}
    orders = db.select(ActiveOrder.id).where(ActiveOrder.table_id.in_(dining_ids))
    db.session.execute(db.delete(ActiveOrderItem).where(ActiveOrderItem.active_order_id.in_(orders)))
    db.session.execute(db.delete(ActiveOrder).where(ActiveOrder.table_id.in_(dining_ids)))
    db.session.execute(db.delete(Table).where(Table.table_number >= 0))
    db.session.commit()
    return {"status": "success"}
